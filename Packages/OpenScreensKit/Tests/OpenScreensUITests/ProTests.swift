import Foundation
import Observation
import OpenScreensCore
import RFBTestServer
import RFBTransport
import rootshellVNC
import Testing
@testable import OpenScreensUI

private typealias Rule = HighPerformanceAllowance.Rule

private func makeSettings() throws -> AppSettings {
    // Named by a path in the temporary directory: a plain name would become
    // a file in ~/Library/Preferences for every run.
    let suite = FileManager.default.temporaryDirectory
        .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
    return AppSettings(defaults: try #require(UserDefaults(suiteName: suite)))
}

/// Buying OpenScreens Pro, and what the app takes for bought.
@Suite struct ProModelTests {

    /// The Mac app, and an app somebody builds from the source.
    @Test func aBuildWithoutAStoreHasEverythingAndSellsNothing() async throws {
        let settings = try makeSettings()
        // Not even what another build may have left behind counts.
        settings.hadProWhenLastAsked = true
        let pro = ProModel(settings: settings, store: nil)
        #expect(pro.standing == .everythingIncluded)
        #expect(!pro.isForSale)

        await pro.refresh()
        await pro.loadOffer()
        await pro.buy(.yearly, in: ProStoreWindow())
        await pro.restore()
        #expect(pro.standing == .everythingIncluded)
        #expect(pro.message == nil)
    }

    @Test func theModelTheTestsMakeHasEverything() throws {
        #expect(try SessionTesting.model().pro.standing == .everythingIncluded)
    }

    @Test(arguments: ProPlan.allCases)
    func buyingItUnlocksItAndIsRememberedForTheNextLaunch(_ plan: ProPlan) async throws {
        let settings = try makeSettings()
        let store = StandInProStore(.free)
        let pro = ProModel(settings: settings, store: store)
        #expect(pro.standing == .free)

        await pro.buy(plan, in: ProStoreWindow())
        #expect(store.purchases == [plan])
        #expect(pro.standing == .pro)
        #expect(pro.holding?.plan == plan)
        #expect(pro.message == nil)
        #expect(!pro.isBusy)
        #expect(settings.hadProWhenLastAsked)
        #expect((settings.proIsPaidUntil != nil) == plan.isSubscription)
        // The next launch goes by it before the store has answered.
        #expect(ProModel(settings: settings, store: store).standing == .pro)
    }

    /// A purchase in a beta from TestFlight costs nothing. The app from the
    /// App Store, installed over the beta, went by what that had kept of it,
    /// and had Pro for good.
    @Test func whatWasBoughtInABetaIsNotKept() async throws {
        let settings = try makeSettings()
        let store = StandInProStore(.free)
        store.isForTesting = true
        let pro = ProModel(settings: settings, store: store)
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.standing == .pro)
        #expect(!settings.hadProWhenLastAsked)
        #expect(settings.proIsPaidUntil == nil)
        #expect(ProModel(settings: settings, store: StandInProStore(.free)).standing == .free)
    }

    @Test func whatTheStoreSaysNowGoesBeforeWhatItSaidLast() async throws {
        let settings = try makeSettings()
        settings.hadProWhenLastAsked = true
        let pro = ProModel(settings: settings, store: StandInProStore(.free))
        #expect(pro.standing == .pro)
        #expect(await SessionTesting.waitUntil { pro.standing == .free })
        #expect(!settings.hadProWhenLastAsked)
    }

    @Test func thinkingBetterOfItIsNoError() async throws {
        let pro = ProModel(settings: try makeSettings(), store: StandInProStore(.declining))
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.standing == .free)
        #expect(pro.message == nil)
        #expect(!pro.isWaitingForApproval)
        #expect(!pro.isBusy)
    }

    /// Ask to Buy: a parent agrees later, on a device of their own.
    @Test func aPurchaseThatIsApprovedLaterUnlocksItThen() async throws {
        let store = StandInProStore(.waiting)
        let pro = ProModel(settings: try makeSettings(), store: store)
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.standing == .free)
        #expect(pro.isWaitingForApproval)
        #expect(pro.message == nil)

        store.changeOwnership(to: true)
        #expect(await SessionTesting.waitUntil { pro.standing == .pro })
        #expect(!pro.isWaitingForApproval)
    }

    /// Whoever is asked may take longer than the app stays open. The page
    /// offered it as if nobody had been. A request nobody answers is gone
    /// after a day.
    @Test func whatIsWaitedForOutlastsTheApp() async throws {
        let settings = try makeSettings()
        await ProModel(settings: settings, store: StandInProStore(.waiting)).buy(.yearly, in: ProStoreWindow())
        let next = ProModel(settings: settings, store: StandInProStore(.free))
        #expect(next.isWaitingForApproval)
        settings.askedForProApproval = .now.addingTimeInterval(-25 * 60 * 60)
        #expect(!next.isWaitingForApproval)
    }

    /// Buy was tapped again while a parent had yet to agree, and called off.
    /// The page then said nothing any more of what was still being waited for.
    @Test func aTryThatIsCalledOffLeavesTheEarlierOneWaiting() async throws {
        let store = StandInProStore(.waiting)
        let pro = ProModel(settings: try makeSettings(), store: store)
        await pro.buy(.yearly, in: ProStoreWindow())
        try #require(pro.isWaitingForApproval)
        store.behaviour = .declining
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.isWaitingForApproval)

        store.behaviour = .free
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.standing == .pro)
        #expect(!pro.isWaitingForApproval)
    }

    @Test func aPurchaseThatIsGivenBackIsGone() async throws {
        let settings = try makeSettings()
        let store = StandInProStore(.pro)
        let pro = ProModel(settings: settings, store: store)
        #expect(await SessionTesting.waitUntil { pro.standing == .pro })
        store.changeOwnership(to: false)
        #expect(await SessionTesting.waitUntil { pro.standing == .free })
        #expect(!settings.hadProWhenLastAsked)
    }

    @Test func aPurchaseThatFailsSaysWhy() async throws {
        let pro = ProModel(settings: try makeSettings(), store: StandInProStore(.failing))
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.standing == .free)
        #expect(pro.message == StandInProStore.Failure().errorDescription)
        #expect(!pro.isBusy)
    }

    /// Something may go wrong once the money is taken. Whoever has paid has
    /// it, and is not told that it failed.
    @Test func whoHasPaidHasItWhateverWentWrongAfterwards() async throws {
        let store = StandInProStore(.failing)
        let pro = ProModel(settings: try makeSettings(), store: store)
        #expect(await SessionTesting.waitUntil { pro.standing == .free })
        store.isOwned = true
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.standing == .pro)
        #expect(pro.message == nil)
    }

    @Test func anEarlierPurchaseIsFoundAgain() async throws {
        let pro = ProModel(settings: try makeSettings(), store: StandInProStore(.lost))
        await pro.restore()
        #expect(pro.standing == .pro)
        #expect(pro.message == nil)
    }

    @Test func whereThereIsNothingToRestoreThatIsSaid() async throws {
        let pro = ProModel(settings: try makeSettings(), store: StandInProStore(.free))
        await pro.restore()
        #expect(pro.standing == .free)
        #expect(pro.message != nil)
        // It is about the last thing asked for, and gone with the next.
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.message == nil)
    }

    @Test func aPriceThatIsKnownStaysWhenTheStoreCannotBeReached() async throws {
        let store = StandInProStore(.offline)
        let pro = ProModel(settings: try makeSettings(), store: store)
        #expect(pro.offer == .loading)
        await pro.loadOffer()
        #expect(pro.offer == .unavailable("The App Store cannot be reached right now."))

        store.behaviour = .free
        await pro.loadOffer()
        let prices = try await store.prices()
        #expect(pro.offer == .available(prices))
        store.behaviour = .offline
        await pro.loadOffer()
        #expect(pro.offer == .available(prices))
    }

    /// The App Store has said that it is paid for. Nothing else is waited for.
    @Test func whatIsPaidForIsHadAtOnce() async throws {
        let pro = ProModel(settings: try makeSettings(), store: SlowToListStore())
        let purchase = Task { await pro.buy(.yearly, in: ProStoreWindow()) }
        defer { purchase.cancel() }
        #expect(await SessionTesting.waitUntil(timeout: .seconds(3)) { pro.standing == .pro })
    }

    /// What went wrong yesterday was still there when the page was opened
    /// today.
    @Test func whoeverOpensThePageAnewStartsAfresh() async throws {
        let store = StandInProStore(.failing)
        let pro = ProModel(settings: try makeSettings(), store: store)
        await pro.buy(.yearly, in: ProStoreWindow())
        #expect(pro.message != nil)
        pro.forgetMessage()
        #expect(pro.message == nil)

        // Approval is still waited for, whoever looks.
        store.behaviour = .waiting
        await pro.buy(.yearly, in: ProStoreWindow())
        pro.forgetMessage()
        #expect(pro.isWaitingForApproval)
    }

    /// Two taps are one purchase.
    @Test func oneThingIsAskedOfTheStoreAtATime() async throws {
        let store = StandInProStore(.free)
        let pro = ProModel(settings: try makeSettings(), store: store)
        async let first: Void = pro.buy(.yearly, in: ProStoreWindow())
        async let second: Void = pro.buy(.yearly, in: ProStoreWindow())
        _ = await (first, second)
        #expect(store.purchases.count == 1)
    }
}

/// OpenScreens Pro by the month and by the year: what is over at some point,
/// unless it is paid for again.
@Suite struct ProSubscriptionTests {

    private func makeModel(_ store: StandInProStore, _ settings: AppSettings? = nil) throws -> ProModel {
        ProModel(settings: try settings ?? makeSettings(), store: store)
    }

    /// Nobody tells the app that a subscription was not renewed. It was there
    /// for as long as the app stayed open.
    @Test func whatIsNotRenewedIsOverWhenItsTimeIs() async throws {
        let store = StandInProStore(.yearly)
        let settings = try makeSettings()
        let pro = try makeModel(store, settings)
        #expect(await SessionTesting.waitUntil { pro.standing == .pro })
        store.changeOwnership(to: ProHolding(plan: .yearly, until: .now.addingTimeInterval(0.5)))
        #expect(await SessionTesting.waitUntil(timeout: .seconds(10)) { pro.standing == .free })
        #expect(pro.holding == nil)
        #expect(!settings.hadProWhenLastAsked)
        #expect(settings.proIsPaidUntil == nil)
    }

    /// Two days before the end and in the morning, whatever time of night
    /// somebody subscribed at.
    @Test func theReminderComesInTheMorning() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Istanbul"))
        func date(_ day: Int, _ hour: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour)))
        }
        func reminder(_ renewal: ProRenewal, now: Date) -> Date? {
            renewal.reminder(daysBefore: 2, now: now, calendar: calendar)
        }
        var renewal = ProRenewal(next: .renews, date: try date(15, 3), plan: .yearly, isTrial: true)
        #expect(reminder(renewal, now: try date(1, 3)) == (try date(13, 10)))
        #expect(reminder(renewal, now: try date(13, 11)) == nil, "it is too late for one")
        // Nothing is charged after them.
        renewal.next = .ends
        #expect(reminder(renewal, now: try date(1, 3)) == nil)
        // It is paid for already.
        renewal = ProRenewal(next: .renews, date: try date(15, 3), plan: .yearly)
        #expect(reminder(renewal, now: try date(1, 3)) == nil)
    }

    @Test func whatIsRenewedGoesOn() async throws {
        let store = StandInProStore(.yearly)
        // Long enough for the app to have asked once, on a busy computer too.
        store.holding?.until = .now.addingTimeInterval(3)
        let pro = try makeModel(store)
        #expect(await SessionTesting.waitUntil { pro.standing == .pro })
        let nextYear = Date.now.addingTimeInterval(365 * 24 * 60 * 60)
        store.holding?.until = nextYear
        #expect(await SessionTesting.waitUntil(timeout: .seconds(10)) { pro.holding?.until == nextYear })
        #expect(pro.standing == .pro)
    }

    /// The app was not opened for a long time, and went by what the App Store
    /// had said back then until it had said something new.
    @Test func whatWasPaidForUntilLastWeekIsNotTakenForGranted() throws {
        let settings = try makeSettings()
        settings.hadProWhenLastAsked = true
        settings.proIsPaidUntil = .now.addingTimeInterval(-7 * 24 * 60 * 60)
        #expect(try makeModel(StandInProStore(.free), settings).standing == .free)
        settings.proIsPaidUntil = .now.addingTimeInterval(7 * 24 * 60 * 60)
        #expect(try makeModel(StandInProStore(.free), settings).standing == .pro)
        // Bought for good.
        settings.proIsPaidUntil = nil
        #expect(try makeModel(StandInProStore(.free), settings).standing == .pro)
    }

    /// A store that has lost track says nothing. What it said last stands,
    /// for as long as was paid for and no longer.
    @Test func aStoreThatSaysNothingTakesNothingAwayBeforeItsTime() async throws {
        let settings = try makeSettings()
        settings.hadProWhenLastAsked = true
        settings.proIsPaidUntil = .now.addingTimeInterval(1)
        let pro = ProModel(settings: settings, store: SilentStore())
        await pro.refresh()
        #expect(pro.standing == .pro)
        try await Task.sleep(for: .seconds(1.1))
        await pro.refresh()
        #expect(pro.standing == .free)
    }

    /// The year is what begins with free days, once for each person.
    @Test func theFreeDaysAreSaidWithWhatIsChargedAfterThem() async throws {
        let store = StandInProStore(.free)
        let pro = try makeModel(store)
        await pro.loadOffer()
        #expect(pro.prices?.freeDays == 14)
        #expect(pro.prices?[.monthly]?.freeDays == nil)
        #expect(pro.prices?[.lifetime]?.freeDays == nil)

        await pro.buy(.yearly, in: ProStoreWindow())
        let renewal = try #require(pro.renewal)
        #expect(renewal.isTrial)
        #expect(renewal.next == .renews)
        #expect(renewal.amount == store.price(of: .yearly).text)
        #expect(renewal.text.contains("Free until"))
        #expect(renewal.text.contains(store.price(of: .yearly).text))

        let tried = try makeModel(StandInProStore(.tried))
        await tried.loadOffer()
        #expect(tried.prices?.freeDays == nil)
    }

    /// Cancelled on the App Store's own sheet, which tells the app nothing
    /// but that something is different.
    @Test func whatIsCancelledIsThereUntilTheEnd() async throws {
        let store = StandInProStore(.yearly)
        let pro = try makeModel(store)
        await pro.loadRenewal()
        #expect(pro.renewal?.next == .renews)
        store.next?.next = .ends
        store.changeOwnership(to: store.holding)
        #expect(await SessionTesting.waitUntil { pro.renewal?.next == .ends })
        #expect(pro.standing == .pro)
        #expect(pro.renewal?.text.contains("Cancelled") == true)
    }

    /// Whoever's card has run out has no Pro, and is told why.
    @Test func whoeverCouldNotPayIsToldSo() async throws {
        let pro = try makeModel(StandInProStore(.unpaid))
        await pro.refresh()
        await pro.loadRenewal()
        #expect(pro.standing == .free)
        #expect(pro.renewal?.next == .isUnpaid)
        #expect(pro.renewal?.text.contains("could not take the payment") == true)
    }

    /// Bought for good by somebody who subscribes. The subscription goes on
    /// by itself, and that is known, for it has to be said.
    @Test func whoeverBuysItForGoodHasItForGood() async throws {
        let settings = try makeSettings()
        let store = StandInProStore(.yearly)
        let pro = try makeModel(store, settings)
        await pro.refresh()
        #expect(pro.holding?.plan == .yearly)
        await pro.buy(.lifetime, in: ProStoreWindow())
        #expect(pro.holding == ProHolding(plan: .lifetime))
        #expect(settings.proIsPaidUntil == nil)
        #expect(pro.renewal?.next == .renews)
    }

    /// A parent is asked about the purchase for good. That the child
    /// subscribes meanwhile is no answer to that.
    @Test func somebodyWhoSubscribesMayWaitForMore() async throws {
        let store = StandInProStore(.yearly)
        let pro = try makeModel(store)
        #expect(await SessionTesting.waitUntil { pro.holding != nil })
        store.behaviour = .waiting
        await pro.buy(.lifetime, in: ProStoreWindow())
        #expect(pro.isWaitingForApproval)
        await pro.refresh()
        #expect(pro.isWaitingForApproval)
        store.changeOwnership(to: ProHolding(plan: .lifetime))
        #expect(await SessionTesting.waitUntil { !pro.isWaitingForApproval })
        #expect(pro.holding?.plan == .lifetime)
    }

    // MARK: - What it costs

    private func price(_ plan: ProPlan, _ amount: Decimal, _ code: String = "USD", _ locale: String = "en_US") -> ProPrice {
        let format = Decimal.FormatStyle.Currency(code: code, locale: Locale(identifier: locale))
        return ProPrice(plan: plan, amount: amount, text: amount.formatted(format), format: format)
    }

    /// What it comes to is never said to be less than it is.
    @Test func whatAYearComesToInAMonthIsRoundedUp() {
        #expect(price(.yearly, 19.99).aMonth == "$1.67")
        #expect(price(.yearly, 14.99).aMonth == "$1.25")
        #expect(price(.yearly, 2500, "JPY", "ja_JP").aMonth == "¥209" || price(.yearly, 2500, "JPY", "ja_JP").aMonth == "￥209")
        #expect(price(.monthly, 2.99).aMonth == nil)
        #expect(price(.lifetime, 39.99).aMonth == nil)
    }

    @Test func whatIsSavedInAYearIsNeverMoreThanItIs() {
        #expect(ProPrices([price(.monthly, 2.99), price(.yearly, 19.99)]).savedInAYear == 44)
        #expect(ProPrices([price(.monthly, 2.99), price(.yearly, 14.99)]).savedInAYear == 58)
        // Hardly anything, or nothing to go by.
        #expect(ProPrices([price(.monthly, 1), price(.yearly, 11.9)]).savedInAYear == nil)
        #expect(ProPrices([price(.yearly, 19.99)]).savedInAYear == nil)
        #expect(ProPrices([price(.monthly, 0), price(.yearly, 19.99)]).savedInAYear == nil)
    }

    /// One the App Store has not approved yet, or does not sell there.
    @Test func whatCannotBeBoughtIsNotOffered() {
        let prices = ProPrices([price(.lifetime, 39.99), price(.monthly, 2.99)])
        #expect(prices.plans == [.monthly, .lifetime])
        #expect(prices[.yearly] == nil)
    }

    @Test func eachPlanIsKnownByItsNameInTheAppStore() {
        #expect(ProPlan.allCases.map(\.productID) == [
            "com.burakgon.openscreens.pro.monthly", "com.burakgon.openscreens.pro.yearly",
            "com.burakgon.openscreens.pro.lifetime",
        ])
        for plan in ProPlan.allCases { #expect(ProPlan(productID: plan.productID) == plan) }
        #expect(ProPlan(productID: "com.burakgon.openscreens.tip") == nil)
    }
}

/// A store that has lost track of everything.
private final class SilentStore: ProStore {
    func ownership() async -> ProOwnership? { nil }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
    func prices() async throws -> ProPrices { throw ProStoreError.notReached }
    func buy(_ plan: ProPlan, in window: ProStoreWindow) async throws -> ProPurchase { .cancelled }
    func renewal() async -> ProRenewal? { nil }
    func restore() async throws {}
}

/// A store that has sold it and takes its time to list what was bought.
private final class SlowToListStore: ProStore {
    func ownership() async -> ProOwnership? {
        try? await Task.sleep(for: .seconds(60))
        return nil
    }
    func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
    func prices() async throws -> ProPrices { ProPrices([]) }
    func buy(_ plan: ProPlan, in window: ProStoreWindow) async throws -> ProPurchase { .bought }
    func renewal() async -> ProRenewal? { nil }
    func restore() async throws {}
}

/// A session, as far as the meter is concerned.
@Observable
private final class StandInUser: HighPerformanceUser {
    var showsHighPerformance: Bool
    private(set) var goesWithout = 0
    private(set) var takenUpAgain = 0
    /// How often it cannot be told, as a session that is just connecting
    /// again.
    var refusals = 0

    init(showsHighPerformance: Bool) {
        self.showsHighPerformance = showsHighPerformance
    }

    func goOnWithoutHighPerformance() {
        goesWithout += 1
        if refusals > 0 { refusals -= 1 } else { showsHighPerformance = false }
    }

    func takeUpHighPerformanceAgain() {
        takenUpAgain += 1
    }

    var toldItRunsLow: ToldItRunsLow?
    var lostHighPerformance = false
    var goesOnWithoutHighPerformance = false

    func acknowledgeLostHighPerformance() {
        lostHighPerformance = false
    }
}

/// Counting the High Performance that is on screen. One after another: they
/// go by the clock, and on a busy computer each kept the others waiting past
/// the moment they look for.
@Suite(.serialized) struct HighPerformanceMeterTests {

    private struct Fixture {
        let settings: AppSettings
        let store: StandInProStore?
        let pro: ProModel
        let meter: HighPerformanceMeter
        let user: StandInUser

        var left: TimeInterval { settings.highPerformanceAllowance.left() }
    }

    /// How long the store's sheet is up in a test that looks at what happens
    /// behind it: longer than a busy computer keeps the test waiting.
    private static let longEnoughToLook = Duration.seconds(2)

    /// - Parameter left: The seconds left today.
    private func makeFixture(
        store: StandInProStore? = StandInProStore(.free), left: TimeInterval = Rule.perDay, inUse: Bool = true
    ) throws -> Fixture {
        let settings = try makeSettings()
        if left < Rule.perDay {
            settings.highPerformanceAllowance.use(Rule.perDay - left)
        }
        settings.hadProWhenLastAsked = store?.isOwned ?? false
        let pro = ProModel(settings: settings, store: store)
        let meter = HighPerformanceMeter(settings: settings, pro: pro)
        meter.interval = .milliseconds(20)
        let user = StandInUser(showsHighPerformance: inUse)
        meter.follow { [user] }
        return Fixture(settings: settings, store: store, pro: pro, meter: meter, user: user)
    }

    @Test func whatIsOnScreenIsCountedAndNothingElse() async throws {
        let fixture = try makeFixture(inUse: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.left == Rule.perDay)

        fixture.user.showsHighPerformance = true
        #expect(await SessionTesting.waitUntil { fixture.left < Rule.perDay })

        fixture.user.showsHighPerformance = false
        // The stretch that was under way is counted to its end, which takes
        // a busy computer a while.
        try await Task.sleep(for: .milliseconds(500))
        let left = fixture.left
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.left == left)
        #expect(fixture.user.goesWithout == 0)
    }

    @Test(arguments: [StandInProStore.Behaviour?.none, .pro])
    func nothingIsCountedWhereThereIsNoLimit(_ behaviour: StandInProStore.Behaviour?) async throws {
        let fixture = try makeFixture(store: behaviour.map(StandInProStore.init), left: 0)
        #expect(!fixture.meter.isLimited)
        #expect(fixture.meter.allowsHighPerformance)
        let before = fixture.settings.highPerformanceAllowance
        try await Task.sleep(for: .milliseconds(150))
        #expect(fixture.settings.highPerformanceAllowance == before)
        #expect(fixture.user.goesWithout == 0)
        #expect(!fixture.meter.isRunningLow)
    }

    @Test func aSessionGoesOnWithoutItWhenTodaysIsUsedUp() async throws {
        let fixture = try makeFixture(left: 0.1)
        #expect(await SessionTesting.waitUntil { fixture.user.goesWithout == 1 })
        #expect(fixture.left == 0)
        #expect(fixture.meter.minutesLeft == 0)
        #expect(!fixture.meter.allowsHighPerformance)
        // Once is enough.
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.user.goesWithout == 1)
    }

    /// One with a Windows PC, or in Standard, is not made to connect again.
    @Test func aSessionInAnotherModeIsLeftAlone() async throws {
        let fixture = try makeFixture(left: 0.1)
        let other = StandInUser(showsHighPerformance: false)
        fixture.meter.follow { [fixture.user, other] }
        #expect(await SessionTesting.waitUntil { fixture.user.goesWithout == 1 })
        #expect(other.goesWithout == 0)
    }

    /// What was bought on another device a moment ago is not cut off here.
    @Test func theStoreIsAskedOnceMoreBeforeAnythingStops() async throws {
        let store = StandInProStore(.free)
        let fixture = try makeFixture(store: store, left: 0.3)
        // Not before the model has asked for the first time, as it does when
        // the app starts.
        #expect(await SessionTesting.waitUntil { fixture.left < 0.25 })
        #expect(fixture.pro.standing == .free)
        store.isOwned = true
        #expect(await SessionTesting.waitUntil { fixture.pro.standing == .pro })
        #expect(fixture.user.goesWithout == 0)
    }

    /// The App Store's sheet is up, and the last seconds went by behind it.
    /// The session was ended, and stayed so once it was paid for.
    @Test func nothingStopsWhileProIsBeingBought() async throws {
        let fixture = try makeFixture(left: 0.1)
        fixture.store?.timeToBuy = Self.longEnoughToLook
        let purchase = Task { await fixture.pro.buy(.yearly, in: ProStoreWindow()) }
        #expect(await SessionTesting.waitUntil { fixture.left == 0 && fixture.pro.isBusy })
        #expect(fixture.user.goesWithout == 0)
        await purchase.value
        #expect(fixture.pro.standing == .pro)
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.user.goesWithout == 0)
    }

    @Test func whoThinksBetterOfItGoesOnWithout() async throws {
        let fixture = try makeFixture(store: StandInProStore(.declining), left: 0.1)
        fixture.store?.timeToBuy = Self.longEnoughToLook
        let purchase = Task { await fixture.pro.buy(.yearly, in: ProStoreWindow()) }
        #expect(await SessionTesting.waitUntil { fixture.left == 0 && fixture.pro.isBusy })
        await purchase.value
        #expect(await SessionTesting.waitUntil { fixture.user.goesWithout == 1 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.user.goesWithout == 1)
    }

    /// Midnight went by behind the App Store's sheet, and nobody counted the
    /// new day's minutes.
    @Test func aDayThatBeganMeanwhileIsCounted() async throws {
        let fixture = try makeFixture(store: StandInProStore(.declining), left: 0.1)
        fixture.store?.timeToBuy = Self.longEnoughToLook
        let purchase = Task { await fixture.pro.buy(.yearly, in: ProStoreWindow()) }
        #expect(await SessionTesting.waitUntil { fixture.left == 0 && fixture.pro.isBusy })
        let tomorrow = Date.now.addingTimeInterval(24 * 60 * 60)
        fixture.meter.now = { tomorrow }
        await purchase.value
        #expect(await SessionTesting.waitUntil {
            fixture.settings.highPerformanceAllowance.left(at: tomorrow) < Rule.perDay
        })
        #expect(fixture.user.goesWithout == 0)
    }

    /// The app stayed in front past midnight, and the menu had yesterday's
    /// minutes. Nothing is done to a session then, only what is said changes.
    @Test func theMinutesAreTheNewDaysFromMidnightOn() async throws {
        let fixture = try makeFixture(left: 0, inUse: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.meter.minutesLeft == 0)
        let tomorrow = Date.now.addingTimeInterval(24 * 60 * 60)
        fixture.meter.now = { tomorrow }
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await SessionTesting.waitUntil { fixture.meter.minutesLeft == Int(Rule.perDay / 60) })
        #expect(fixture.user.takenUpAgain == 0)
    }

    /// It was just connecting again, by itself or in another mode, and kept
    /// High Performance for as long as it was open.
    @Test func aSessionThatCannotBeToldIsToldAfterwards() async throws {
        let fixture = try makeFixture(left: 0.1)
        fixture.user.refusals = 2
        #expect(await SessionTesting.waitUntil { fixture.user.goesWithout == 3 })
        #expect(!fixture.user.showsHighPerformance)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.user.goesWithout == 3)

        // The next one is counted and told like the first.
        fixture.user.showsHighPerformance = true
        #expect(await SessionTesting.waitUntil { fixture.user.goesWithout == 4 })
    }

    /// The App Store's sheet can be left up, with the desktop on a display
    /// beside it.
    @Test func aPurchaseThatIsLeftLyingKeepsNothingForGood() async throws {
        let store = StandInProStore(.free)
        store.timeToBuy = .seconds(60)
        let fixture = try makeFixture(store: store, left: 0.1)
        fixture.meter.patience = .milliseconds(300)
        let purchase = Task { await fixture.pro.buy(.yearly, in: ProStoreWindow()) }
        defer { purchase.cancel() }
        #expect(await SessionTesting.waitUntil { fixture.left == 0 && fixture.pro.isBusy })
        #expect(fixture.user.goesWithout == 0)
        #expect(await SessionTesting.waitUntil(timeout: .seconds(3)) { fixture.user.goesWithout == 1 })
        #expect(fixture.pro.isBusy)
    }

    @Test func thePersonIsToldWhenLittleIsLeft() async throws {
        let fixture = try makeFixture(left: Rule.runningLow + 0.05)
        #expect(!fixture.meter.saysRunningLow(in: fixture.user))
        #expect(await SessionTesting.waitUntil { fixture.meter.saysRunningLow(in: fixture.user) })
        #expect(fixture.meter.minutesLeft == 5)

        fixture.meter.acknowledgeRunningLow(in: fixture.user)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!fixture.meter.saysRunningLow(in: fixture.user), "it was said twice")
    }

    /// Five minutes are long enough to forget what was read. The last one is
    /// said again, and that is all.
    @Test func theLastMinuteIsSaidOnceMore() async throws {
        let fixture = try makeFixture(left: Rule.runningLow)
        #expect(await SessionTesting.waitUntil { fixture.meter.saysRunningLow(in: fixture.user) })
        fixture.meter.acknowledgeRunningLow(in: fixture.user)
        #expect(!fixture.meter.saysRunningLow(in: fixture.user))

        // Far enough from the last minute that a slow computer does not get
        // there by itself.
        fixture.settings.highPerformanceAllowance.use(Rule.runningLow - 90)
        #expect(await SessionTesting.waitUntil { fixture.meter.minutesLeft == 2 })
        #expect(!fixture.meter.saysRunningLow(in: fixture.user))
        fixture.settings.highPerformanceAllowance.use(31)
        #expect(await SessionTesting.waitUntil { fixture.meter.saysRunningLow(in: fixture.user) })
        #expect(fixture.meter.minutesLeft == 1)

        fixture.meter.acknowledgeRunningLow(in: fixture.user)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!fixture.meter.saysRunningLow(in: fixture.user), "it was said a third time")
    }

    // MARK: The page that opens by itself

    /// A fixture in which nothing speaks against the page but what a test
    /// changes about it.
    ///
    /// - Parameter left: The seconds left today: half of what there is.
    private func makeFixtureWithThePageDue(
        _ store: StandInProStore? = StandInProStore(.free), left: TimeInterval = Rule.perDay / 2
    ) async throws -> Fixture {
        let fixture = try makeFixture(store: store, left: left)
        // What it costs is found out by itself, once High Performance is on
        // screen.
        if store?.behaviour == .free {
            #expect(await SessionTesting.waitUntil { fixture.pro.prices != nil })
        }
        return fixture
    }

    /// The first time is when somebody has just seen what it is, and not
    /// when they had a glance at it.
    @Test func thePageOpensAfterTheFirstRealLook() async throws {
        let fixture = try await makeFixtureWithThePageDue(left: Rule.perDay - Rule.tried + 60)
        #expect(!fixture.meter.opensPage(after: fixture.user))
        fixture.settings.highPerformanceAllowance.use(60)
        #expect(fixture.meter.opensPage(after: fixture.user))
    }

    /// After that, whoever gets by with what there is has nothing to buy.
    @Test func thePageOpensAgainOnADayThatIsHalfUsed() async throws {
        let fixture = try await makeFixtureWithThePageDue(left: Rule.perDay / 2 + 60)
        fixture.pro.pageWasSeen(at: .now.addingTimeInterval(-ProPrompt.Rule.timeBeforeAgain))
        #expect(!fixture.meter.opensPage(after: fixture.user))
        fixture.settings.highPerformanceAllowance.use(60)
        #expect(fixture.meter.opensPage(after: fixture.user))
        // Not on the next morning, for what was done the day before.
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        fixture.meter.now = { tomorrow }
        #expect(!fixture.meter.opensPage(after: fixture.user))
    }

    @Test func thePageOpensAfterASessionThatShowsWhatIsForSaleAndOnlyOnce() async throws {
        let fixture = try await makeFixtureWithThePageDue()
        #expect(fixture.meter.opensPage(after: fixture.user))
        // One in another mode showed nothing of what is for sale.
        #expect(!fixture.meter.opensPage(after: StandInUser(showsHighPerformance: false)))

        fixture.pro.pageWasSeen()
        #expect(!fixture.meter.opensPage(after: fixture.user))
        #expect(fixture.settings.proPrompt.timesSeen == 1)
    }

    /// A fixture whose session has run out of High Performance and gone on in
    /// Standard, and says so.
    private func makeFixtureThatRanOut() async throws -> Fixture {
        let fixture = try await makeFixtureWithThePageDue(left: 0.3)
        #expect(await SessionTesting.waitUntil { fixture.user.goesWithout == 1 })
        fixture.user.goesOnWithoutHighPerformance = true
        fixture.user.lostHighPerformance = true
        #expect(fixture.meter.saysUsedUp(for: fixture.user))
        return fixture
    }

    /// Who needs more than there is in a day is who the page is for. A notice
    /// that came and went while they were at something is not an answer.
    @Test func thePageOpensAfterASessionThatRanOut() async throws {
        let fixture = try await makeFixtureThatRanOut()
        fixture.meter.acknowledgeUsedUp(for: fixture.user)
        #expect(fixture.meter.opensPage(after: fixture.user))
    }

    /// The app was started on a day that had none left. High Performance was
    /// never on screen, and what Pro costs is known all the same, or the page
    /// would stay away.
    @Test func thePageOpensAfterASessionThatHadNoneToBeginWith() async throws {
        let fixture = try makeFixture(left: 0, inUse: false)
        #expect(!fixture.meter.opensPage(after: fixture.user))
        fixture.user.goesOnWithoutHighPerformance = true
        #expect(await SessionTesting.waitUntil { fixture.meter.opensPage(after: fixture.user) })
    }

    /// The notice over the session offers Pro. Nobody who has put it away is
    /// asked once more when they leave.
    @Test func whoeverPutTheOfferAwayIsNotAskedAgain() async throws {
        let ranOut = try await makeFixtureThatRanOut()
        ranOut.meter.acknowledgeUsedUp(for: ranOut.user, wasPutAway: true)
        #expect(!ranOut.meter.opensPage(after: ranOut.user))

        let lastMinute = try await makeFixtureWithThePageDue(left: 50)
        #expect(await SessionTesting.waitUntil { lastMinute.meter.saysRunningLow(in: lastMinute.user) })
        lastMinute.meter.acknowledgeRunningLow(in: lastMinute.user, wasPutAway: true)
        #expect(!lastMinute.meter.opensPage(after: lastMinute.user))

        // With minutes left nothing was offered, and nothing declined.
        let low = try await makeFixtureWithThePageDue(left: Rule.runningLow)
        #expect(await SessionTesting.waitUntil { low.meter.saysRunningLow(in: low.user) })
        low.meter.acknowledgeRunningLow(in: low.user, wasPutAway: true)
        #expect(low.meter.opensPage(after: low.user))
    }

    @Test func thePageDoesNotOpenForWhoHasPro() async throws {
        let fixture = try await makeFixtureWithThePageDue()
        await fixture.pro.buy(.yearly, in: ProStoreWindow())
        #expect(!fixture.meter.opensPage(after: StandInUser(showsHighPerformance: true)))
        // Nor is it counted that they look at it.
        let before = fixture.settings.proPrompt
        fixture.pro.pageWasSeen()
        #expect(fixture.settings.proPrompt == before)
    }

    /// A page that nobody asked for is not to say that it knows no price.
    @Test func thePageDoesNotOpenWithoutAPrice() async throws {
        let fixture = try await makeFixtureWithThePageDue(StandInProStore(.offline))
        #expect(await SessionTesting.waitUntil {
            if case .unavailable = fixture.pro.offer { true } else { false }
        })
        #expect(!fixture.meter.opensPage(after: fixture.user))
    }

    @Test func thePageDoesNotOpenWhileAPurchaseIsWaitedFor() async throws {
        let store = StandInProStore(.free)
        let fixture = try await makeFixtureWithThePageDue(store)
        store.behaviour = .waiting
        await fixture.pro.buy(.yearly, in: ProStoreWindow())
        #expect(!fixture.meter.opensPage(after: fixture.user))
    }

    @Test func aBuildThatSellsNothingHasNoPageToOpen() async throws {
        let fixture = try await makeFixtureWithThePageDue(nil)
        #expect(!fixture.meter.opensPage(after: fixture.user))
        #expect(fixture.pro.prices == nil)
    }

    /// What is said of it in the library is for computers that have it.
    @Test func onlyAMacThatIsReachedDirectlyMayHaveIt() throws {
        let settings = try makeSettings()
        let mac = Computer(name: "Studio", host: "studio.local")
        #expect(mac.mayHaveHighPerformance(as: settings))

        var other = mac
        other.kind = .linux
        #expect(!other.mayHaveHighPerformance(as: settings))
        other = mac
        other.ssh.isEnabled = true
        #expect(!other.mayHaveHighPerformance(as: settings))
        other = mac
        other.remoteProtocol = .rdp
        #expect(!other.mayHaveHighPerformance(as: settings))
        settings.computersWithoutHighPerformance.insert(mac.id)
        #expect(!mac.mayHaveHighPerformance(as: settings))
    }

    /// One session goes on in Standard, and another ends: whoever was told
    /// of the first had not been told of the second.
    @Test func eachSessionSaysThatLittleIsLeft() async throws {
        let fixture = try makeFixture(left: Rule.runningLow)
        #expect(await SessionTesting.waitUntil { fixture.meter.saysRunningLow(in: fixture.user) })
        fixture.meter.acknowledgeRunningLow(in: fixture.user)

        let next = StandInUser(showsHighPerformance: true)
        #expect(fixture.meter.saysRunningLow(in: next))
        // One in Standard has nothing to lose.
        next.showsHighPerformance = false
        #expect(!fixture.meter.saysRunningLow(in: next))

        // The next day runs out like this one did.
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        fixture.meter.now = { tomorrow }
        fixture.settings.highPerformanceAllowance.use(Rule.perDay - Rule.runningLow, at: tomorrow)
        #expect(await SessionTesting.waitUntil { fixture.meter.saysRunningLow(in: fixture.user) })
    }

    /// Not a look later: a session that is opened with four minutes left
    /// says so as it opens.
    @Test func aSessionOpenedWithLittleLeftSaysSoAtOnce() async throws {
        let fixture = try makeFixture(left: Rule.runningLow - 60, inUse: false)
        fixture.meter.interval = .seconds(60)
        #expect(!fixture.meter.saysRunningLow(in: fixture.user))
        fixture.user.showsHighPerformance = true
        #expect(await SessionTesting.waitUntil(timeout: .seconds(3)) {
            fixture.meter.saysRunningLow(in: fixture.user)
        })
    }

    @Test func buyingProBringsItBackAndEndsTheCounting() async throws {
        let fixture = try makeFixture(left: Rule.runningLow)
        #expect(await SessionTesting.waitUntil { fixture.meter.isRunningLow })

        await fixture.pro.buy(.yearly, in: ProStoreWindow())
        #expect(await SessionTesting.waitUntil { fixture.user.takenUpAgain > 0 })
        #expect(!fixture.meter.isRunningLow)
        #expect(fixture.meter.allowsHighPerformance)
        try await Task.sleep(for: .milliseconds(50))
        let left = fixture.left
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.left == left)
    }

    @Test func anotherDayHasItsOwn() async throws {
        let fixture = try makeFixture(left: 0, inUse: false)
        #expect(!fixture.meter.allowsHighPerformance)
        #expect(fixture.meter.minutesLeft == 0)

        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        fixture.meter.refresh()
        #expect(fixture.user.takenUpAgain == 0)
        fixture.meter.now = { tomorrow }
        fixture.meter.refresh()
        #expect(fixture.meter.allowsHighPerformance)
        #expect(fixture.meter.minutesLeft == Int(Rule.perDay / 60))
        // A session left open overnight was without it until it was closed.
        #expect(fixture.user.takenUpAgain == 1)
    }

    /// The library said that it was used up, and the page it leads to that
    /// there was a minute left.
    @Test func tooLittleToStartInIsNoneButToASessionThatIsUp() throws {
        let fixture = try makeFixture(left: Rule.leastToStart - 20, inUse: false)
        #expect(fixture.meter.minutesLeft == 1)
        #expect(!fixture.meter.allowsHighPerformance)
        #expect(fixture.meter.minutesToUse == 0)

        fixture.user.showsHighPerformance = true
        #expect(fixture.meter.minutesToUse == 1)

        #expect(try makeFixture(left: Rule.leastToStart + 1, inUse: false).meter.minutesToUse == 2)
    }

    @Test func aWarningDoesNotOutlastItsDay() async throws {
        let fixture = try makeFixture(left: Rule.runningLow)
        #expect(await SessionTesting.waitUntil { fixture.meter.isRunningLow })
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        fixture.meter.now = { tomorrow }
        #expect(await SessionTesting.waitUntil { !fixture.meter.isRunningLow })
        #expect(fixture.user.goesWithout == 0)
    }

    /// With Picture in Picture up the app runs on behind the lock screen, and
    /// draws nothing.
    @Test func whatIsBehindTheLockScreenIsNotCounted() async throws {
        let fixture = try makeFixture()
        #expect(await SessionTesting.waitUntil { fixture.left < Rule.perDay })
        fixture.meter.isScreenLocked = { true }
        let left = fixture.left
        try await Task.sleep(for: .milliseconds(150))
        #expect(fixture.left == left)
        fixture.meter.isScreenLocked = { false }
        #expect(await SessionTesting.waitUntil { fixture.left < left })
    }

    @Test func thatItIsUsedUpIsNotSaidAgainAtTheNextLaunch() async throws {
        let fixture = try makeFixture(left: 0, inUse: false)
        #expect(fixture.meter.saysUsedUp(for: fixture.user))
        fixture.meter.acknowledgeUsedUp(for: fixture.user)
        #expect(!fixture.meter.saysUsedUp(for: fixture.user))
        let next = HighPerformanceMeter(settings: fixture.settings, pro: fixture.pro)
        #expect(!next.saysUsedUp(for: fixture.user))
        // A session that loses it under somebody's hands says so each time.
        fixture.user.lostHighPerformance = true
        #expect(next.saysUsedUp(for: fixture.user))
        // Left open overnight, it said that the new day's was used up.
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: .now))
        next.now = { tomorrow }
        #expect(!next.saysUsedUp(for: fixture.user))
    }

    /// The picture, the clipboard and files that are sent are not encrypted
    /// any more from then on, and nobody is to find that out for themselves.
    @Test func whatStandardDoesWithoutIsSaidBeforeAndAfter() throws {
        for news in [HighPerformanceNews.runningLow(minutes: 1), .usedUp] {
            #expect(news.offersPro)
            let direct = try #require(news.detail(hasOwnSession: false, isTunnelled: false))
            let tunnelled = try #require(news.detail(hasOwnSession: false, isTunnelled: true))
            #expect(direct.contains("picture, clipboard and files not encrypted"))
            // Through Tailscale they are.
            #expect(!tunnelled.contains("encrypted"))
            for detail in [direct, tunnelled] {
                #expect(detail.contains("no sound"))
                #expect(detail.contains("own desktop size"))
            }
        }
    }

    /// With minutes left there is one thing to know, and nothing to buy yet.
    /// A session that will end has more to say, and says it in time.
    @Test func withMinutesLeftOnlyThatIsSaid() {
        let news = HighPerformanceNews.runningLow(minutes: 5)
        #expect(!news.offersPro)
        #expect(news.detail(hasOwnSession: false, isTunnelled: false) == nil)
        #expect(news.detail(hasOwnSession: true, isTunnelled: false)?.contains("this session ends") == true)
        #expect(HighPerformanceNews.runningLow(minutes: 1)
            .detail(hasOwnSession: true, isTunnelled: false)?.contains("this session ends") == true)
    }

    /// Holds the main actor, where the counting is done.
    private func sleepThrough(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// An app that is put to sleep shows nothing, and wakes to find that
    /// hours have gone by.
    @Test func timeTheAppSleptThroughIsNotCounted() async throws {
        let fixture = try makeFixture()
        #expect(await SessionTesting.waitUntil { fixture.left < Rule.perDay })
        let before = fixture.left
        sleepThrough(2.5)
        fixture.user.showsHighPerformance = false
        try await Task.sleep(for: .milliseconds(100))
        #expect(before - fixture.left < 1.5)
    }
}

/// Sessions on a day whose High Performance is used up.
@Suite(.serialized)
struct SessionWithoutHighPerformanceTests {

    /// A session with a Mac, started and set up, whether or not anything
    /// answers at the other end.
    private func startSession(
        store: StandInProStore?, left: TimeInterval, configure: (inout Computer) -> Void = { _ in }
    ) throws -> (RemoteSession, AppModel, Computer.ID) {
        let model = try SessionTesting.model(proStore: store)
        if left < Rule.perDay {
            model.settings.highPerformanceAllowance.use(Rule.perDay - left)
        }
        var computer = SessionTesting.computer(port: try closedPort(), kind: .mac)
        computer.username = "me"
        computer.settings.quality = .highPerformance
        configure(&computer)
        let saved = model.library.add(computer)
        try model.credentials.setPassword("secret", for: saved.id)
        let session = model.sessions.open(saved)
        session.start()
        return (session, model, saved.id)
    }

    @Test func aSessionStartsInStandardAndSaysWhy() throws {
        let (session, model, id) = try startSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session) }
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(session.isWithoutHighPerformance)
        #expect(session.activeQuality == .standard)
        #expect(session.requestedQuality == .highPerformance)
        #expect(session.fallbackReason != nil)
        // It is for this connection. The computer keeps what it is set to.
        #expect(session.settings.quality == .highPerformance)
        #expect(try #require(model.library.computer(id)).settings.quality == .highPerformance)
    }

    @Test func withSomeLeftItStartsInHighPerformance() throws {
        let (session, model, _) = try startSession(store: StandInProStore(.free), left: Rule.leastToStart + 5)
        defer { model.sessions.close(session) }
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(!session.isWithoutHighPerformance)
        #expect(session.fallbackReason == nil)
    }

    @Test func aBuildThatSellsNothingHasNoLimit() throws {
        let (session, model, _) = try startSession(store: nil, left: 0)
        defer { model.sessions.close(session) }
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(!session.isWithoutHighPerformance)
    }

    /// An SSH tunnel does not carry High Performance, and Remote Desktop
    /// has no modes. The day's is no reason for anything there.
    @Test func whatNeverHasHighPerformanceIsNotSaidToBeWithoutIt() throws {
        let (tunnelled, first, _) = try startSession(store: StandInProStore(.free), left: 0) {
            $0.ssh.isEnabled = true
        }
        defer { first.sessions.close(tunnelled) }
        #expect(!tunnelled.isWithoutHighPerformance)
        let (windows, second, _) = try startSession(store: StandInProStore(.free), left: 0) {
            $0.kind = .windows
            $0.remoteProtocol = .rdp
        }
        defer { second.sessions.close(windows) }
        #expect(!windows.isWithoutHighPerformance)
        #expect(windows.fallbackReason == nil)
        // Saved as a Mac once, with a Mac's mode, and put right since.
        let (linux, third, _) = try startSession(store: StandInProStore(.free), left: 0) { $0.kind = .linux }
        defer { third.sessions.close(linux) }
        #expect(!linux.isWithoutHighPerformance)
        #expect(linux.fallbackReason == nil)
    }

    /// A Mac with an Intel processor goes on in Standard by itself, on any
    /// day. It was told that the day's was used up, and that Pro has no
    /// limit, which would have changed nothing.
    @Test func aMacThatCannotDoItIsNotToldOfTheLimit() async throws {
        let server = try SessionTesting.server()
        defer { server.stop() }
        let port = try await server.start()
        let (session, model, id) = try startSession(store: StandInProStore(.free), left: Rule.perDay) {
            $0.port = Int(port)
        }
        // It answers like a Mac that has only Standard.
        try #require(await SessionTesting.waitUntil { session.isConnected && session.activeQuality == .standard })
        #expect(session.canHaveHighPerformance)
        #expect(session.doesWithoutByItself)
        // Not before High Performance had time to come.
        session.noteWhetherItHasHighPerformance(after: 10)
        #expect(session.canHaveHighPerformance)
        session.noteWhetherItHasHighPerformance(after: 60)
        #expect(!session.canHaveHighPerformance)
        model.sessions.close(session)

        // The next session, on a day that has none left.
        model.settings.highPerformanceAllowance.use(Rule.perDay)
        let next = model.sessions.open(try #require(model.library.computer(id)))
        defer { model.sessions.close(next) }
        next.start()
        try #require(await SessionTesting.waitUntil { next.isConnected })
        #expect(!next.isWithoutHighPerformance)
        #expect(next.engine.configuration.videoQualityMode == .adaptive)
        #expect(next.fallbackReason == nil)

        // It has a newer macOS by now, and shows it. The limit is its too.
        next.engine.isHighPerformanceMode = true
        #expect(next.canHaveHighPerformance)
        next.goOnWithoutHighPerformance()
        #expect(model.settings.computersWithoutHighPerformance.isEmpty)
        #expect(await SessionTesting.waitUntil {
            next.engine.configuration.videoQualityMode == .standard && next.isConnected
        })
        #expect(next.isWithoutHighPerformance)
    }

    /// The first attempt failed on a day that had none left, and the next
    /// is made with Pro.
    @Test func tryingAgainGoesByWhatThereIsByThen() async throws {
        let store = StandInProStore(.free)
        let (session, model, _) = try startSession(store: store, left: 0)
        defer { model.sessions.close(session) }
        try #require(await SessionTesting.waitUntil { session.hasFailed })
        #expect(session.isWithoutHighPerformance)

        await model.pro.buy(.yearly, in: ProStoreWindow())
        session.retry()
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(!session.isWithoutHighPerformance)
    }

    /// Choosing Standard is not doing without.
    @Test func aSessionSetToStandardIsNotWithoutAnything() throws {
        let (session, model, _) = try startSession(store: StandInProStore(.free), left: 0) {
            $0.settings.quality = .standard
        }
        defer { model.sessions.close(session) }
        #expect(!session.isWithoutHighPerformance)
        #expect(session.fallbackReason == nil)
    }

    // MARK: - With a computer that answers

    /// The same, connected to a server on this Mac that the app takes for
    /// another Mac.
    private func connectSession(
        store: StandInProStore, left: TimeInterval, kind: ComputerKind = .mac,
        change: (inout ConnectionSettings) -> Void = { _ in }
    ) async throws -> (RemoteSession, AppModel, RFBTestServer) {
        let server = try SessionTesting.server()
        let port = try await server.start()
        let (session, model, _) = try startSession(store: store, left: left) {
            $0.port = Int(port)
            $0.kind = kind
            // Whoever runs the tests keeps their clipboard to themselves.
            $0.settings.sharedClipboard = false
            change(&$0.settings)
        }
        try #require(await SessionTesting.waitUntil { SessionTesting.isUp(session) })
        return (session, model, server)
    }

    /// Does something that has the session connect again, and waits for it.
    private func connectsAgain(
        _ session: RemoteSession, to server: RFBTestServer, _ change: () -> Void
    ) async throws {
        // The engine takes no other change until it is done with the last one.
        try await Task.sleep(for: .milliseconds(50))
        server.clearEvents()
        change()
        try #require(await server.waitForEvents(timeout: .seconds(15)) { $0.contains(.connected) })
        try #require(await SessionTesting.waitUntil { session.isConnected })
    }

    private func tomorrow() throws -> Date {
        try #require(Calendar.current.date(byAdding: .day, value: 1, to: .now))
    }

    /// The card over the session said that the connection was interrupted,
    /// to somebody who had just paid for High Performance.
    @Test func aChangeOfModeIsNotCalledAnInterruption() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        try #require(session.engine.configuration.videoQualityMode == .standard)

        // There is some again.
        let day = try tomorrow()
        model.highPerformance.now = { day }
        session.takeUpHighPerformanceAgain()
        #expect(session.reconnectionWords(attempt: 1) == ("Changing to High Performance…", "This takes a moment."))
        #expect(session.reconnectionWords(attempt: 2) == ("Changing to High Performance…", "Attempt 2"))
        try #require(await SessionTesting.waitUntil { session.changeover == nil && session.isConnected })

        // And it is used up.
        var allowance = model.settings.highPerformanceAllowance
        allowance.use(HighPerformanceAllowance.Rule.perDay, at: day)
        model.settings.highPerformanceAllowance = allowance
        session.goOnWithoutHighPerformance()
        #expect(session.reconnectionWords(attempt: 1) == ("Changing to Standard…", "This takes a moment."))
        try #require(await SessionTesting.waitUntil { session.changeover == nil && session.isConnected })

        // The same mode once more, as from the menu.
        session.reconnect()
        #expect(session.reconnectionWords(attempt: 1) == ("Reconnecting…", "This takes a moment."))
        try #require(await SessionTesting.waitUntil { session.changeover == nil && session.isConnected })

        // This one was.
        server.endSessions(announced: false)
        try #require(await SessionTesting.waitUntil {
            if case .reconnecting = session.phase { return true }
            return false
        })
        #expect(session.reconnectionWords(attempt: 1) == ("Reconnecting…", "The connection was interrupted."))
    }

    @Test func buyingProWithASessionOpenTakesItUp() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        #expect(session.engine.configuration.videoQualityMode == .standard)

        await model.pro.buy(.yearly, in: ProStoreWindow())
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .adaptive && session.isConnected
        })
        #expect(!session.isWithoutHighPerformance)
    }

    /// A session left open overnight stayed in Standard, and said that the
    /// day's was used up with all of it there.
    @Test func theNextDayAnOpenSessionHasItAgain() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        let day = try tomorrow()
        model.highPerformance.now = { day }
        // The app comes to the front.
        model.highPerformance.refresh()
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .adaptive && session.isConnected
        })
        #expect(!session.isWithoutHighPerformance)
    }

    /// The engine connects again by itself with what it was given last.
    @Test func aSessionThatConnectsAgainByItselfHasItAgainToo() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        let day = try tomorrow()
        model.highPerformance.now = { day }
        server.endSessions(announced: false)
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .adaptive && session.isConnected
        })
        #expect(!session.isWithoutHighPerformance)
    }

    /// The menu had High Performance ticked with Standard on screen, and
    /// choosing it did nothing.
    @Test func theMenuShowsStandardAndLeadsBack() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        #expect(session.chosenQuality == .standard)
        #expect(session.settings.quality == .highPerformance)

        // With none left that is said once more, and the session goes on.
        #expect(!session.lostHighPerformance)
        session.choose(.highPerformance)
        #expect(session.lostHighPerformance)
        #expect(session.isConnected)
        // What is ticked already changes nothing, least of all the computer.
        session.choose(.standard)
        #expect(session.settings.quality == .highPerformance)

        let day = try tomorrow()
        model.highPerformance.now = { day }
        session.choose(.highPerformance)
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .adaptive && session.isConnected
        })
        #expect(session.chosenQuality == .highPerformance)
        #expect(!session.lostHighPerformance)
    }

    /// Set to Standard, and High Performance chosen with none left for
    /// today: the session connected again as it was, without a word.
    @Test func choosingItWithNoneLeftSaysSo() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0) {
            $0.quality = .standard
        }
        defer { model.sessions.close(session); server.stop() }
        #expect(!session.isWithoutHighPerformance)
        // As it was said earlier that day, in another session.
        model.settings.highPerformanceAllowance.usedUpWasSaid()

        session.choose(.highPerformance)
        #expect(await SessionTesting.waitUntil { session.isWithoutHighPerformance && session.isConnected })
        #expect(model.highPerformance.saysUsedUp(for: session))
    }

    /// Standard shows the display that is chosen, whichever way a session
    /// came to be in it.
    @Test func anotherDisplayIsShownWithoutHighPerformanceToo() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        session.update {
            $0.displays = .single
            $0.preferredDisplayID = 7
        }
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.preferredDisplayID == 7 && session.isConnected
        })
    }

    /// Whoever is at the Mac is asked whether to share their screen each
    /// time High Performance connects. That is not done to them unasked.
    @Test func whoeverIsAtTheMacIsNotAskedAgainUnasked() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.console, in: session, asksConsoleUser: true)
        #expect(try #require(session.fallbackReason).contains("used up"))
        await model.pro.buy(.yearly, in: ProStoreWindow())
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.isWithoutHighPerformance)
        #expect(session.engine.configuration.videoQualityMode == .standard)
        // The menu went on saying that today's was used up, and that there
        // is no limit with what had just been bought.
        #expect(try #require(session.fallbackReason).contains("There is High Performance again"))
        #expect(try #require(session.fallbackReason).contains("asks whoever is at the Mac"))

        // Nor by what has the session connect again for something else.
        try await connectsAgain(session, to: server) { session.reconnect() }
        #expect(session.engine.configuration.videoQualityMode == .standard)
        try await connectsAgain(session, to: server) {
            session.update {
                $0.displays = .single
                $0.preferredDisplayID = 7
            }
        }
        #expect(session.engine.configuration.preferredDisplayID == 7)
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(session.isWithoutHighPerformance)

        // It is the user's to begin, from the menu.
        try await connectsAgain(session, to: server) { session.choose(.highPerformance) }
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(!session.isWithoutHighPerformance)
        #expect(session.fallbackReason == nil)
    }

    /// There was some again while the session was connecting once more, which
    /// it did in Standard. It said that it had High Performance.
    @Test func whatComesWhileItConnectsIsTakenUpOnceItHas() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        try #require(await SessionTesting.waitUntil { session.isWithoutHighPerformance })
        let day = try tomorrow()
        session.reconnect()
        model.highPerformance.now = { day }
        session.takeUpHighPerformanceAgain()
        #expect(session.isWithoutHighPerformance)
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .adaptive && session.isConnected
        })
        #expect(!session.isWithoutHighPerformance)
    }

    /// Standard that the computer is set to meanwhile is no lack of anything.
    @Test func standardSetWhileItConnectsIsNotDoingWithout() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        try #require(session.isWithoutHighPerformance)
        session.reconnect()
        session.update { $0.quality = .standard }
        #expect(!session.isWithoutHighPerformance)
        #expect(session.fallbackReason == nil)
    }

    /// Nor is it for a computer that has no High Performance to do without.
    @Test func aComputerThatHasNoneDoesNotDoWithout() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: 0, kind: .linux
        ) { $0.quality = .standard }
        defer { model.sessions.close(session); server.stop() }
        session.reconnect()
        session.update { $0.quality = .highPerformance }
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(!session.isWithoutHighPerformance)
        #expect(session.fallbackReason == nil)
    }

    /// A build that sells nothing knows no limit, whatever comes in between.
    @Test func aBuildThatSellsNothingNeverDoesWithout() async throws {
        let model = try SessionTesting.model()
        let server = try SessionTesting.server()
        defer { server.stop() }
        var computer = SessionTesting.computer(port: try await server.start(), kind: .mac)
        computer.username = "me"
        computer.settings.sharedClipboard = false
        computer.settings.quality = .standard
        let saved = model.library.add(computer)
        try model.credentials.setPassword("secret", for: saved.id)
        let session = model.sessions.open(saved)
        defer { model.sessions.close(session) }
        session.start()
        try #require(await SessionTesting.waitUntil { session.isConnected })

        session.reconnect()
        // While it connects again, which the engine does in Standard.
        session.update { $0.quality = .highPerformance }
        #expect(session.engine.configuration.videoQualityMode == .standard)
        #expect(!session.isWithoutHighPerformance)
        #expect(session.fallbackReason == nil)
    }

    /// Past midnight with the app in front the menu said that somebody would
    /// be asked once more, where nobody had been.
    @Test func thereIsMoreAtMidnightForWhoeverChoosesIt() async throws {
        let (session, model, server) = try await connectSession(store: StandInProStore(.free), left: 0)
        defer { model.sessions.close(session); server.stop() }
        model.highPerformance.refresh()
        // As a menu that is open shows it.
        var shown: String?
        let menu = Task {
            await observeValues { session.fallbackReason } handle: { reason in
                shown = reason
                return true
            }
        }
        defer { menu.cancel() }
        #expect(await SessionTesting.waitUntil { shown?.contains("used up") == true })

        let day = try tomorrow()
        model.highPerformance.now = { day }
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        #expect(await SessionTesting.waitUntil {
            shown == "There is High Performance again. Choose it to go back to it."
        })
        #expect(session.isWithoutHighPerformance)
        session.choose(.highPerformance)
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(await SessionTesting.waitUntil { session.isConnected })
        #expect(session.fallbackReason == nil)
    }

    /// A link leads to a Mac as far as it says. A Linux computer behind one
    /// was told that the day's was used up, and that Pro has no limit.
    @Test func aLinkToWhatIsNoMacSaysNothingOfTheLimit() async throws {
        let model = try SessionTesting.model(proStore: StandInProStore(.free))
        model.settings.highPerformanceAllowance.use(Rule.perDay)
        let server = try SessionTesting.server()
        defer { server.stop() }
        let port = try await server.start()
        let session = model.sessions.open(ConnectionTarget(
            host: "127.0.0.1", port: Int(port), username: "me", password: "secret"))
        defer { model.sessions.close(session) }
        session.update(keepsChange: false) {
            $0.quality = .highPerformance
            $0.sharedClipboard = false
        }
        session.start()
        #expect(session.isWithoutHighPerformance)
        try #require(await SessionTesting.waitUntil { session.isConnected })
        #expect(await SessionTesting.waitUntil { !session.isWithoutHighPerformance })
        #expect(session.fallbackReason == nil)
        // Nothing is done about it either.
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.isConnected)
        #expect(session.engine.configuration.videoQualityMode == .standard)
    }

    /// Only High Performance has a session of one's own on a Mac somebody
    /// else is using. Going on in Standard would have shown their screen,
    /// with whatever is typed going there.
    @Test func aSessionOfOnesOwnEndsAndSaysWhy() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)
        #expect(session.hasOwnSession)

        model.settings.highPerformanceAllowance.use(Rule.perDay)
        session.goOnWithoutHighPerformance()
        #expect(await SessionTesting.waitUntil { session.hasFailed })
        #expect(session.endedWithHighPerformance)
        #expect(!session.isConnected)
        guard case .failed(let reason) = session.phase else { return }
        #expect(reason.contains("you will see their screen"))

        // Connecting again is the user's to choose, and begins anew.
        session.retry()
        #expect(!session.endedWithHighPerformance)
        #expect(await SessionTesting.waitUntil { session.isConnected })
    }

    /// It ended in a window nobody looked at, behind Picture in Picture.
    /// Opening the computer again counted as trying again, and showed the
    /// screen of whoever is at the Mac without a word.
    @Test func openingItAgainDoesNotShowSomebodyElsesScreenUnasked() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)
        model.settings.highPerformanceAllowance.use(Rule.perDay)
        session.goOnWithoutHighPerformance()
        try #require(await SessionTesting.waitUntil { session.hasFailed })

        #expect(model.sessions.open(session.computer) === session)
        #expect(session.endedWithHighPerformance)
        #expect(session.hasFailed)

        // Once there is High Performance again it is opened as any other.
        await model.pro.buy(.yearly, in: ProStoreWindow())
        #expect(model.sessions.open(session.computer) === session)
        #expect(!session.endedWithHighPerformance)
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(await SessionTesting.waitUntil { session.isConnected })
    }

    /// Whoever logs in as themselves on a Mac somebody else is using opened
    /// it on a day with only Standard left, and saw that one's screen without
    /// a word. A Mac that is asked for Standard does not ask whose it is to
    /// be.
    @Test func aMacWithOnesOwnSessionSaysWhatStandardShowsFirst() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { server.stop() }
        let id = session.computer.id
        #expect(model.settings.computersWithOwnSession.isEmpty)
        try await choose(.ownSession, in: session)
        #expect(model.settings.computersWithOwnSession == [id])
        model.sessions.close(session)

        // There is some left, and the Mac will ask.
        let second = model.sessions.open(try #require(model.library.computer(id)))
        second.start()
        #expect(await SessionTesting.waitUntil { second.isConnected })
        model.sessions.close(second)

        model.settings.highPerformanceAllowance.use(Rule.perDay)
        let third = model.sessions.open(try #require(model.library.computer(id)))
        defer { model.sessions.close(third) }
        third.start()
        guard case .failed(let reason) = third.phase else {
            Issue.record("it connects without a word")
            return
        }
        #expect(reason.contains("you will see their screen"))
        #expect(third.wouldGoOnWithPro)
        // Not by itself either, when its view appears once more.
        third.startIfNeverStarted()
        #expect(model.sessions.open(third.computer) === third)
        #expect(third.hasFailed)

        // Trying again is an answer.
        third.retry()
        #expect(third.isWithoutHighPerformance)
        #expect(await SessionTesting.waitUntil { third.isConnected })
    }

    /// Whoever last asked to see the other's screen knows whose it is.
    @Test func whoeverSharesTheScreenIsToldNothing() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { server.stop() }
        let id = session.computer.id
        model.settings.computersWithOwnSession = [id]
        try await choose(.console, in: session)
        #expect(model.settings.computersWithOwnSession.isEmpty)
        model.sessions.close(session)

        model.settings.highPerformanceAllowance.use(Rule.perDay)
        let next = model.sessions.open(try #require(model.library.computer(id)))
        defer { model.sessions.close(next) }
        next.start()
        #expect(await SessionTesting.waitUntil { next.isConnected })
        #expect(next.isWithoutHighPerformance)
    }

    /// Whoever bought Pro from the card of a session that had ended was
    /// still warned off trying again, and shown the way to Pro.
    @Test func aSessionThatEndedSaysWhenItCanBeHadAgain() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)
        model.settings.highPerformanceAllowance.use(Rule.perDay)
        session.goOnWithoutHighPerformance()
        try #require(await SessionTesting.waitUntil { session.hasFailed })
        #expect(session.wouldGoOnWithPro)
        guard case .failed(let before) = session.phase else { return }
        #expect(before.contains("you will see their screen"))

        await model.pro.buy(.yearly, in: ProStoreWindow())
        #expect(!session.wouldGoOnWithPro)
        guard case .failed(let after) = session.phase else {
            Issue.record("it did something by itself")
            return
        }
        #expect(after.contains("try again"))
        session.retry()
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(await SessionTesting.waitUntil { session.isConnected })
    }

    /// The Mac is to be locked whenever a session ends, and this one is
    /// ended by the app.
    @Test func aMacThatIsToBeLockedIsLockedThenToo() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay
        ) { $0.lockOnDisconnect = true }
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)
        session.goOnWithoutHighPerformance()
        #expect(await SessionTesting.waitUntil { session.hasFailed })
        let keys = SessionTesting.keys(from: server)
        #expect(keys.contains("+71"))
        #expect(keys.contains("-71"))
        #expect(keys.count == 6, "\(keys)")
    }

    /// The network was lost in the day's last minute, and Try Again showed
    /// the screen of whoever is at the Mac.
    @Test func tryingAgainDoesNotShowSomebodyElsesScreenUnasked() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)
        // The person at the Mac ends it, which the engine leaves at that.
        server.endSessions(announced: true)
        try #require(await SessionTesting.waitUntil { session.hasFailed })
        #expect(!session.endedWithHighPerformance)
        model.settings.highPerformanceAllowance.use(Rule.perDay - Rule.leastToStart + 1)

        session.retry()
        #expect(session.endedWithHighPerformance)
        #expect(session.hasFailed)
        guard case .failed(let reason) = session.phase else { return }
        #expect(reason.contains("you will see their screen"))
        // Said, and theirs to choose from there on.
        session.retry()
        #expect(!session.endedWithHighPerformance)
        #expect(await SessionTesting.waitUntil { session.isConnected })
        #expect(session.engine.configuration.videoQualityMode == .standard)
    }

    /// In the day's last minute no session starts in High Performance. One of
    /// the user's own that was connected again by hand went to Standard, and
    /// so to the screen of whoever is at the Mac.
    @Test func aSessionOfOnesOwnIsNotReconnectedToSomebodyElsesScreen() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)

        // With time left it is the same session again.
        session.reconnect()
        #expect(!session.endedWithHighPerformance)
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        try #require(await SessionTesting.waitUntil { session.isConnected })

        model.settings.highPerformanceAllowance.use(Rule.perDay - Rule.leastToStart + 1)
        session.reconnect()
        #expect(session.endedWithHighPerformance)
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        #expect(await SessionTesting.waitUntil { session.hasFailed })
    }

    /// Going to Standard by hand is somebody's own choice, and they can come
    /// back from it whatever is left.
    @Test func standardThatWasChosenDoesNotEndASessionOfOnesOwn() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        try await choose(.ownSession, in: session)
        model.settings.highPerformanceAllowance.use(Rule.perDay)

        for quality in [QualityMode.standard, .highPerformance] {
            session.choose(quality)
            #expect(!session.endedWithHighPerformance)
            #expect(await SessionTesting.waitUntil {
                session.engine.configuration.videoQualityMode == .standard && session.isConnected
            })
        }
        #expect(session.isWithoutHighPerformance)
    }

    /// A Mac that is saved as something else has the same limit. It would
    /// otherwise be connected again and again, each time in High Performance.
    @Test func aMacThatIsSavedAsSomethingElseGoesOnInStandardToo() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay, kind: .linux)
        defer { model.sessions.close(session); server.stop() }
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        model.settings.highPerformanceAllowance.use(Rule.perDay)

        session.goOnWithoutHighPerformance()
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .standard && session.isConnected
        })
        #expect(session.isWithoutHighPerformance)
    }

    /// A second window with the same session was closed, and what the first
    /// one went on showing was not counted.
    @Test func aSessionInTwoWindowsIsOnTheScreenWhileOneIs() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        session.engine.isHighPerformanceMode = true
        #expect(session.showsHighPerformance)

        let (first, second) = (UUID(), UUID())
        session.window(first, isOnScreen: true)
        session.window(second, isOnScreen: true)
        session.window(second, isOnScreen: false)
        #expect(session.showsHighPerformance)
        session.window(first, isOnScreen: false)
        #expect(!session.showsHighPerformance)
        session.window(first, isOnScreen: true)
        #expect(session.showsHighPerformance)
    }

    @Test func anyOtherSessionGoesOnInStandard() async throws {
        let (session, model, server) = try await connectSession(
            store: StandInProStore(.free), left: Rule.perDay)
        defer { model.sessions.close(session); server.stop() }
        #expect(session.engine.configuration.videoQualityMode == .adaptive)
        model.settings.highPerformanceAllowance.use(Rule.perDay)

        session.goOnWithoutHighPerformance()
        #expect(session.lostHighPerformance)
        #expect(await SessionTesting.waitUntil {
            session.engine.configuration.videoQualityMode == .standard && session.isConnected
        })
        #expect(session.isWithoutHighPerformance)
        #expect(!session.endedWithHighPerformance)
    }

    /// Answers the question a Mac somebody else is using puts.
    private func choose(
        _ choice: VNCAppleSessionChoice, in session: RemoteSession, asksConsoleUser: Bool = false
    ) async throws {
        let asked = Task {
            await session.chooseSession(VNCAppleSessionChoiceRequest(
                host: "127.0.0.1", port: 5900, consoleUserName: "Ada", asksConsoleUser: asksConsoleUser))
        }
        try #require(await SessionTesting.waitUntil {
            if case .awaitingSessionChoice = session.phase { return true }
            return false
        })
        session.answerSessionChoice(choice)
        #expect(await asked.value == choice)
    }
}
