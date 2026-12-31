import Foundation

/// A way to pay for OpenScreens Pro. What there is with it is the same with
/// each of them.
public nonisolated enum ProPlan: String, CaseIterable, Identifiable, Sendable {
    // In the order in which the page has them beside one another.
    case monthly, yearly, lifetime

    public var id: Self { self }

    /// What App Store Connect and RevenueCat call it.
    var productID: String { "com.burakgon.openscreens.pro.\(rawValue)" }

    init?(productID: String) {
        guard let plan = Self.allCases.first(where: { $0.productID == productID }) else { return nil }
        self = plan
    }

    /// Whether it is paid for again and again, until it is cancelled.
    var isSubscription: Bool { self != .lifetime }

    var name: String {
        switch self {
        case .monthly: String(localized: "Monthly", comment: "A plan of OpenScreens Pro")
        case .yearly: String(localized: "Yearly", comment: "A plan of OpenScreens Pro")
        case .lifetime: String(localized: "Lifetime", comment: "A plan of OpenScreens Pro")
        }
    }
}

// MARK: - What it costs

/// What a plan costs the person, in the money of their own App Store.
public nonisolated struct ProPrice: Equatable, Sendable {
    let plan: ProPlan
    /// What is charged, once or each time.
    let amount: Decimal
    /// The same, as the App Store writes it.
    let text: String
    /// How the App Store writes any amount in that money.
    let format: Decimal.FormatStyle.Currency
    /// The days there are for free before the first payment. Nil where there
    /// are none, and for whoever has had theirs.
    var freeDays: Int?

    /// What a year comes to in a month, and never less than it does.
    var aMonth: String? {
        guard plan == .yearly else { return nil }
        return (amount / 12).formatted(format.rounded(rule: .up))
    }
}

/// What each plan costs. One that cannot be bought is not in it.
public nonisolated struct ProPrices: Equatable, Sendable {
    private let prices: [ProPlan: ProPrice]

    init(_ prices: [ProPrice]) {
        self.prices = Dictionary(prices.map { ($0.plan, $0) }) { first, _ in first }
    }

    subscript(plan: ProPlan) -> ProPrice? { prices[plan] }

    /// Those that can be bought, in the order of the page.
    var plans: [ProPlan] { ProPlan.allCases.filter { prices[$0] != nil } }

    /// How much less a year costs than twelve single months, in hundredths,
    /// and never more than it is. Nil where that is not worth a word.
    var savedInAYear: Int? {
        guard let year = prices[.yearly]?.amount, let month = prices[.monthly]?.amount, month > 0 else { return nil }
        let saved = Int(((1 - year / (month * 12)) * 100).asDouble.rounded(.down))
        return saved >= 5 ? saved : nil
    }

    /// The days somebody who takes a year has for free first, if any.
    var freeDays: Int? { prices[.yearly]?.freeDays }
}

private nonisolated extension Decimal {
    var asDouble: Double { NSDecimalNumber(decimal: self).doubleValue }
}

// MARK: - What the person has

/// What a person has of Pro, as their store has it on record.
public nonisolated struct ProHolding: Equatable, Sendable {
    var plan: ProPlan
    /// When what is paid for is over, unless it is paid for again. Nil for
    /// what is never over.
    var until: Date?
    /// Whether it was bought where nobody pays: in a beta from TestFlight, or
    /// in a test. It is good there and nowhere else, so it is not kept for
    /// later. The app from the App Store may be installed over the beta, finds
    /// what the beta kept, and its App Store knows nothing of the purchase.
    var isForTesting = false
}

/// What becomes of a subscription once what is paid for is over.
public nonisolated struct ProRenewal: Equatable, Sendable {
    enum Next: Equatable, Sendable {
        /// It is paid for again.
        case renews
        /// The person has cancelled it.
        case ends
        /// The store could not take the payment, and goes on trying.
        case isUnpaid
    }

    var next: Next
    /// The day that happens on. For one that is not paid for, the day until
    /// which Pro is there all the same, if it is.
    var date: Date?
    /// What is charged on that day, as the store writes it.
    var amount: String?
    /// What it is from that day on. The person may have chosen another.
    var plan: ProPlan
    /// Whether the days until then cost nothing.
    var isTrial = false

    /// When to remind somebody that their free days are nearly over: some days
    /// before, and in the morning, for whoever subscribed at night is not to
    /// be woken by it. Nil where nothing is charged afterwards, and once it
    /// is too late.
    func reminder(daysBefore days: Int, now: Date = .now, calendar: Calendar = .current) -> Date? {
        guard isTrial, next == .renews, let date,
              let day = calendar.date(byAdding: .day, value: -days, to: date),
              let morning = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day),
              morning > now else { return nil }
        return morning
    }

    /// All of that in words, for whoever has it.
    var text: String {
        let day = date?.formatted(date: .long, time: .omitted)
        switch (next, day) {
        case (.renews, let day?) where isTrial:
            guard let amount else { return String(localized: "Free until \(day). Then it is paid for.") }
            return switch plan {
            case .monthly: String(localized: "Free until \(day). Then \(amount) a month.")
            default: String(localized: "Free until \(day). Then \(amount) a year.")
            }
        case (.renews, let day?):
            guard let amount else { return String(localized: "Renews on \(day).") }
            return String(localized: "Renews on \(day) for \(amount).")
        case (.ends, let day?):
            return isTrial
                ? String(localized: "Free until \(day). Then it ends, and nothing is charged.")
                : String(localized: "Cancelled. You have Pro until \(day).")
        case (.isUnpaid, let day?):
            return String(
                localized: "The App Store could not take the payment. You have Pro until \(day) while it tries again.")
        case (.isUnpaid, nil):
            return String(localized: "The App Store could not take the payment, and tries again.")
        case (.renews, nil):
            return String(localized: "It renews by itself until you cancel it.")
        case (.ends, nil):
            return String(localized: "Cancelled. It is not renewed.")
        }
    }
}
