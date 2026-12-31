import Foundation
import Observation
import OpenScreensCore

/// OpenScreens Pro: whether this build sells it, what the person has of it,
/// and buying it.
///
/// Only the app from the App Store sells anything. Every other build has all
/// of OpenScreens and no store, and then nothing here ever asks for anything
/// or says a word: that goes for the Mac app and for an app somebody builds
/// from the source.
@Observable
public final class ProModel {
    /// What each way to the page is called over a session: by what is there,
    /// and that it is Pro's, so that nobody takes it for something they have.
    static let wayThere = String(localized: "No Limit with Pro…")

    public enum Standing: Equatable, Sendable {
        /// This build sells nothing, and nothing in it is held back.
        case everythingIncluded
        /// The app from the App Store, without Pro.
        case free
        case pro
    }

    /// What there is to buy, as the page that sells it shows it.
    public enum Offer: Equatable, Sendable {
        case loading
        case available(ProPrices)
        /// The store did not say, and why.
        case unavailable(String)
    }

    public private(set) var offer = Offer.loading
    /// What the person has, once the store has said.
    public private(set) var holding: ProHolding?
    /// What becomes of their subscription. Also for whoever has lost Pro
    /// because a payment did not go through, and can still see to that.
    public private(set) var renewal: ProRenewal?
    /// Whether the store is at work on something the person asked for.
    public private(set) var isBusy = false
    /// Whether somebody else still has to agree to the purchase. Kept, for
    /// they may take longer than the app stays open. A request nobody answers
    /// is gone after a day, as the App Store has it.
    public private(set) var isWaitingForApproval: Bool {
        get {
            guard let asked = settings.askedForProApproval else { return false }
            return abs(asked.timeIntervalSinceNow) < 24 * 60 * 60
        }
        set {
            guard newValue || settings.askedForProApproval != nil else { return }
            settings.askedForProApproval = newValue ? .now : nil
        }
    }
    /// What to tell the person about what they last asked for, when it did
    /// not end the way they meant it to.
    public var message: String?

    private var isOwned: Bool
    @ObservationIgnored private let store: (any ProStore)?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var changesTask: Task<Void, Never>?
    @ObservationIgnored private var endTask: Task<Void, Never>?

    /// - Parameter store: Nil in a build that sells nothing.
    init(settings: AppSettings, store: (any ProStore)?) {
        self.settings = settings
        self.store = store
        // The store takes a moment to answer, and a session may be opened
        // before it has. Until then what it said last time goes, for as long
        // as was paid for by then.
        isOwned = store != nil && settings.hadProWhenLastAsked && settings.proIsPaidUntil.map { $0 > .now } ?? true
        guard let store else { return }
        // Listened to before the first question, which may take its time.
        let changes = store.changes()
        changesTask = Task { [weak self] in
            await self?.refresh()
            for await _ in changes {
                guard let self else { return }
                await self.refresh()
                await self.loadRenewal()
            }
        }
    }

    isolated deinit {
        changesTask?.cancel()
        endTask?.cancel()
    }

    public var standing: Standing {
        guard store != nil else { return .everythingIncluded }
        return isOwned ? .pro : .free
    }

    /// Whether this build sells anything, bought by now or not.
    public var isForSale: Bool { store != nil }

    /// Asks the store what the person has. Costs little, and is done
    /// whenever the answer is about to matter.
    public func refresh() async {
        guard let store else { return }
        switch await store.ownership() {
        case .bought(let found)?: take(found)
        case ProOwnership.none?: take(nil)
        case nil:
            // What it said last stands, for as long as it said.
            if let until = holding?.until ?? settings.proIsPaidUntil, until <= .now { take(nil) }
        }
    }

    private func take(_ found: ProHolding?) {
        // Whoever subscribes may still wait for somebody to agree to the
        // purchase for good.
        if let found, !isOwned || found.plan == .lifetime { isWaitingForApproval = false }
        if holding != found { holding = found }
        if isOwned != (found != nil) { isOwned = found != nil }
        let isKept = found.map { !$0.isForTesting } ?? false
        if settings.hadProWhenLastAsked != isKept { settings.hadProWhenLastAsked = isKept }
        let until = isKept ? found?.until : nil
        if settings.proIsPaidUntil != until { settings.proIsPaidUntil = until }
        askAgain(at: found?.until)
    }

    /// Asks again once what is paid for is over. The next payment has come by
    /// then, or has not: nobody says so when it has not.
    private func askAgain(at date: Date?) {
        endTask?.cancel()
        endTask = date.map { date in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(date.timeIntervalSinceNow, 0) + 1))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
    }

    /// Finds out what becomes of the person's subscription, for the page that
    /// shows it.
    func loadRenewal() async {
        guard let store else { return }
        let found = await store.renewal()
        if renewal != found { renewal = found }
    }

    // MARK: - The page

    /// What each plan costs, once the store has said.
    var prices: ProPrices? {
        if case .available(let prices) = offer { prices } else { nil }
    }

    /// Finds out what Pro costs ahead of the page, for one that opens by
    /// itself or on the way from a session, where nobody is to look at a page
    /// that is still waiting for the store.
    func prepareOffer() async {
        guard standing == .free, prices == nil else { return }
        await loadOffer()
    }

    /// Whether the page may open by itself, as far as Pro has a say in it:
    /// see ``ProPrompt``. Not without a price. A page that nobody asked for
    /// and that says it knows none is worse than no page.
    func mayOpenByItself(at now: Date = .now) -> Bool {
        standing == .free && prices != nil && !isBusy && !isWaitingForApproval
            && settings.proPrompt.isDue(at: now)
    }

    /// The page is on screen, however it came to be.
    func pageWasSeen(at now: Date = .now) {
        guard standing == .free else { return }
        settings.proPrompt.wasSeen(at: now)
    }

    /// The person was offered Pro over a session, and put that away.
    func offerWasDeclined(at now: Date = .now) {
        guard standing == .free else { return }
        settings.proPrompt.wasDeclined(at: now)
    }

    /// Finds out what Pro costs, for the page that sells it.
    public func loadOffer() async {
        guard let store else { return }
        // Prices that are known stay on show while they are asked for again.
        if case .available = offer {} else { offer = .loading }
        do {
            offer = .available(try await store.prices())
        } catch {
            if case .available = offer { return }
            offer = .unavailable(error.localizedDescription)
        }
    }

    /// Whoever opens the page anew has not asked for anything yet.
    public func forgetMessage() {
        guard !isBusy else { return }
        message = nil
    }

    /// - Parameter window: Where the store asks for confirmation.
    func buy(_ plan: ProPlan, in window: ProStoreWindow) async {
        guard let store, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        do {
            let purchase = try await store.buy(plan, in: window)
            // Before anything else is asked: it is paid for.
            if purchase == .bought {
                isOwned = true
                holding = ProHolding(plan: plan)
                isWaitingForApproval = false
            }
            await refresh()
            // What was called off changes nothing about an earlier try that
            // somebody still has to agree to.
            if purchase == .waitingForApproval { isWaitingForApproval = true }
            await loadRenewal()
        } catch {
            // What has gone wrong may have gone wrong after the purchase
            // was made. The person has then paid, and that is what counts.
            await refresh()
            if !isOwned { message = error.localizedDescription }
        }
    }

    /// Finds a purchase made before: on another device, or on this one
    /// before the app was deleted.
    public func restore() async {
        guard let store, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        do {
            try await store.restore()
            await refresh()
            if !isOwned {
                message = String(
                    localized: "The App Store has no OpenScreens Pro for this Apple Account, or what there was has ended.")
            }
        } catch is CancellationError {
            // The person did not want to sign in after all.
        } catch {
            await refresh()
            if !isOwned { message = error.localizedDescription }
        }
    }
}
