#if os(iOS)
import OpenScreensCore
import StoreKit
import SwiftUI

/// The App Store, where OpenScreens Pro is paid for by the month, by the year
/// or once, and is there on every device of the person who pays for it.
///
/// What counts is what the App Store has on this device, which works with
/// and without a network. Nobody else is asked, and somebody who buys
/// nothing is not known to anybody by this app's doing: the App Store knows
/// who buys what, and only a purchase that was made is written down with
/// RevenueCat, where the people who make the app keep their books.
final class AppStoreProStore: ProStore {
    /// Where purchases are written down, if anywhere.
    private let books: (any PurchaseBooks)?
    private var products: [ProPlan: Product] = [:]
    /// The purchase made in this run, until the App Store's own list has it.
    private var justBought: StoreKit.Transaction?

    init(books: (any PurchaseBooks)?) {
        self.books = books
    }

    /// A build sells Pro when it was made with the key to the books, which
    /// is what a release for the App Store is made with. Any other build,
    /// such as one from the source, has everything and no store.
    static func forThisBuild() -> (any ProStore)? {
        guard let key = RevenueCatBooks.keyOfThisBuild else { return nil }
        return AppStoreProStore(books: RevenueCatBooks(key: key))
    }

    // MARK: - Having it

    func ownership() async -> ProOwnership? {
        var held: [StoreKit.Transaction] = []
        // What is on this list is had, a subscription that is late to be
        // paid among it for as long as the App Store waits.
        for await result in StoreKit.Transaction.currentEntitlements {
            let transaction = result.unsafePayloadValue
            guard ProPlan(productID: transaction.productID) != nil, transaction.revocationDate == nil else { continue }
            writeDown(result)
            held.append(transaction)
        }
        var isOnRecord = !held.isEmpty
        if held.isEmpty {
            // The list comes up empty now and then for somebody who has bought
            // it, so the purchases themselves are looked at before anything is
            // taken away.
            for plan in ProPlan.allCases {
                guard let latest = await StoreKit.Transaction.latest(for: plan.productID) else { continue }
                isOnRecord = true
                let transaction = latest.unsafePayloadValue
                if Self.isGood(transaction) {
                    writeDown(latest)
                    held.append(transaction)
                } else if justBought?.id == transaction.id {
                    // Given back, or no longer shared with the family. Whoever
                    // has bought it again since is not asked to wait until this
                    // says so.
                    justBought = nil
                }
            }
        }
        if let justBought, Self.isGood(justBought) { held.append(justBought) }
        if let best = Self.best(of: held) { return .bought(Self.holding(by: best)) }
        return isOnRecord ? ProOwnership.none : nil
    }

    /// Whether a purchase is still good by what it says itself.
    private static func isGood(_ transaction: StoreKit.Transaction) -> Bool {
        transaction.revocationDate == nil && !transaction.isUpgraded
            && transaction.expirationDate.map { $0 > .now } ?? true
    }

    /// The one that lasts the longest: whoever has bought Pro for good has it
    /// for good, with a subscription beside it or not.
    private static func best(of held: [StoreKit.Transaction]) -> StoreKit.Transaction? {
        held.max { ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture) }
    }

    private static func holding(by transaction: StoreKit.Transaction) -> ProHolding {
        ProHolding(
            plan: ProPlan(productID: transaction.productID) ?? .lifetime,
            // Over, and still had: the App Store waits for the payment.
            until: transaction.expirationDate.flatMap { $0 > .now ? $0 : nil },
            isForTesting: transaction.environment != .production)
    }

    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            // From the start: a purchase that somebody else has to agree
            // to, one made on another device, a renewal and one given back all
            // come this way, and the App Store sends what it could not deliver
            // before as well.
            let purchases = Task { [weak self] in
                for await result in StoreKit.Transaction.updates {
                    guard let self else { break }
                    if await self.settle(result) { continuation.yield() }
                }
                continuation.finish()
            }
            // A subscription that is cancelled, or not renewed, is no purchase.
            let renewals = Task {
                for await _ in Product.SubscriptionInfo.Status.updates { continuation.yield() }
            }
            continuation.onTermination = { _ in
                purchases.cancel()
                renewals.cancel()
            }
        }
    }

    /// Takes in a purchase that came by itself.
    ///
    /// - Returns: Whether it was about Pro.
    private func settle(_ result: VerificationResult<StoreKit.Transaction>) async -> Bool {
        let transaction = result.unsafePayloadValue
        guard ProPlan(productID: transaction.productID) != nil else { return false }
        if transaction.revocationDate == nil {
            // Renewals of long ago may come after what was bought today.
            justBought = Self.best(of: [justBought, transaction].compactMap(\.self).filter(Self.isGood))
            writeDown(result)
        } else if justBought?.originalID == transaction.originalID {
            justBought = nil
        }
        // Told that it is taken care of, or it comes again at every launch.
        await transaction.finish()
        return true
    }

    func renewal() async -> ProRenewal? {
        var group: String?
        for plan in ProPlan.allCases where plan.isSubscription && group == nil {
            group = await StoreKit.Transaction.latest(for: plan.productID)?.unsafePayloadValue.subscriptionGroupID
        }
        guard let group, let statuses = try? await Product.SubscriptionInfo.status(for: group) else { return nil }
        return statuses.lazy.compactMap(renewal(by:)).first
    }

    private func renewal(by status: Product.SubscriptionInfo.Status) -> ProRenewal? {
        let info = status.renewalInfo.unsafePayloadValue
        let transaction = status.transaction.unsafePayloadValue
        guard let current = ProPlan(productID: transaction.productID) else { return nil }
        let plan = info.autoRenewPreference.flatMap(ProPlan.init(productID:)) ?? current
        var renewal = ProRenewal(
            next: .renews, date: info.renewalDate ?? transaction.expirationDate, amount: amount(of: info, plan: plan),
            plan: plan, isTrial: transaction.offer?.paymentMode == .freeTrial)
        switch status.state {
        case .subscribed:
            guard !info.willAutoRenew else { break }
            renewal.next = .ends
            renewal.date = transaction.expirationDate
        case .inGracePeriod:
            renewal.next = .isUnpaid
            renewal.date = info.gracePeriodExpirationDate
        case .inBillingRetryPeriod:
            renewal.next = .isUnpaid
            renewal.date = nil
        default:
            // Over, or given back.
            return nil
        }
        return renewal
    }

    /// What is charged for the renewal, which for somebody who has subscribed
    /// for long may not be what the App Store asks of others today.
    private func amount(of info: Product.SubscriptionInfo.RenewalInfo, plan: ProPlan) -> String? {
        guard let price = info.renewalPrice, let currency = info.currency else { return nil }
        if let format = products[plan]?.priceFormatStyle, format.currencyCode == currency.identifier {
            return price.formatted(format)
        }
        return price.formatted(.currency(code: currency.identifier))
    }

    // MARK: - Buying it

    func prices() async throws -> ProPrices {
        // Asked each time: a price may have changed, or the person may be in
        // another country's App Store by now.
        var prices: [ProPrice] = []
        for (plan, product) in try await askForProducts() {
            prices.append(ProPrice(
                plan: plan, amount: product.price, text: product.displayPrice, format: product.priceFormatStyle,
                freeDays: await Self.freeDays(of: product)))
        }
        return ProPrices(prices)
    }

    @discardableResult
    private func askForProducts() async throws -> [ProPlan: Product] {
        let found: [Product]
        do {
            found = try await Product.products(for: ProPlan.allCases.map(\.productID))
        } catch {
            throw ProStoreError.notReached
        }
        let known = found.compactMap { product in ProPlan(productID: product.id).map { ($0, product) } }
        guard !known.isEmpty else { throw ProStoreError.notOffered }
        products = Dictionary(known) { first, _ in first }
        return products
    }

    /// The days a subscription has for free first, for somebody who has not
    /// had any.
    private static func freeDays(of product: Product) async -> Int? {
        guard let subscription = product.subscription, let offer = subscription.introductoryOffer,
              offer.paymentMode == .freeTrial, await subscription.isEligibleForIntroOffer else { return nil }
        let length = offer.period.value * offer.periodCount
        return switch offer.period.unit {
        case .day: length
        case .week: length * 7
        // Never more than there are.
        case .month: length * 28
        case .year: length * 365
        @unknown default: nil
        }
    }

    func buy(_ plan: ProPlan, in window: ProStoreWindow) async throws -> ProPurchase {
        if products[plan] == nil { try await askForProducts() }
        guard let product = products[plan] else { throw ProStoreError.notOffered }
        let result: Product.PurchaseResult
        do {
            if let purchase = window.purchase {
                result = try await purchase(product)
            } else {
                result = try await product.purchase()
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        }
        switch result {
        case .success(let verification):
            // Paid for, and so had, even if this device could not check the
            // App Store's signature.
            let transaction = verification.unsafePayloadValue
            justBought = transaction
            await transaction.finish()
            writeDown(verification)
            return .bought
        case .pending:
            return .waitingForApproval
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .cancelled
        }
    }

    func restore() async throws {
        do {
            // Shows the App Store's sign-in where it is needed.
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            throw CancellationError()
        }
    }

    // MARK: - The books

    /// Writes a purchase down, once, and only one the person made themselves.
    /// Of its renewals the App Store tells the books.
    ///
    /// Nobody waits for it. A network that keeps the books out, as one that
    /// blocks trackers may, is not to keep a person from what they have paid
    /// for. What cannot be written now is written at a later launch.
    private func writeDown(_ result: VerificationResult<StoreKit.Transaction>) {
        guard let books, case .verified(let transaction) = result,
              transaction.ownershipType == .purchased, transaction.revocationDate == nil else { return }
        let purchase = PurchaseRecord(
            signedTransaction: result.jwsRepresentation,
            originalTransactionID: String(transaction.originalID),
            productID: transaction.productID,
            // Nothing, for a subscription that begins with free days.
            price: transaction.price,
            currency: transaction.currency?.identifier)
        Task { await books.record(purchase) }
    }
}
#endif
