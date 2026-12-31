#if os(iOS)
import StoreKit
import SwiftUI

extension Color {
    /// Under white letters that have to be read, a price among them. The
    /// usual blue is too light for that in the dark.
    static let proButton = Color(red: 0.04, green: 0.42, blue: 0.94)
}

/// The plans there are, with what each costs, and the button that buys the one
/// that was chosen. What is charged, how often, and when for the first time is
/// said right under that button, in words anybody understands.
///
/// What is charged is the largest price on the page and the first one read.
/// The free days and what a year comes to in a month are smaller, quieter and
/// beneath it, and no button promises them. The App Store turns away an app
/// whose page has it the other way round (guideline 3.1.2(c)), and rightly so.
struct ProOffer: View {
    let occasion: ProOccasion
    @Binding var chosen: ProPlan
    let onClose: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.purchase) private var purchase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var pro: ProModel { model.pro }

    static let waiting = String(
        localized: "Waiting for approval. Pro comes on by itself once the purchase is approved.")

    var body: some View {
        VStack(spacing: 10) {
            // Above the buttons it is about, and on screen with them.
            if pro.isWaitingForApproval {
                notice(Self.waiting, "clock", .secondary)
            }
            if let message = pro.message {
                notice(message, "exclamationmark.triangle.fill", .orange)
            }
            switch pro.offer {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 172)
            case .available(let prices):
                plans(prices)
                if let price = prices.price(chosen: chosen) {
                    buyButton(price)
                    Text(price.terms)
                        .font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ProTerms")
                }
            case .unavailable(let reason):
                Text(reason)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") {
                    Task { await pro.loadOffer() }
                }
                .glassButtonStyle()
            }
            if let onClose, let no {
                Button(no, action: onClose)
                    .font(.body.weight(.medium))
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
            }
            ProLinks()
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    /// The way to say no, wherever the page came to the person and not the
    /// person to the page.
    private var no: LocalizedStringKey? {
        switch occasion {
        case .visit: nil
        case .afterSession: "Not Now"
        case .usedUp(let goesOn): goesOn ? "Continue in Standard" : "Not Now"
        }
    }

    private func notice(_ text: String, _ systemImage: String, _ tint: Color) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
        }
        .font(.footnote)
    }

    // MARK: - The plans

    /// Beside one another, and one under the other for whoever reads large
    /// type.
    private func plans(_ prices: ProPrices) -> some View {
        let isLarge = typeSize >= .xxxLarge
        let layout = isLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 9))
        return layout {
            ForEach(prices.plans) { plan in
                if let price = prices[plan] {
                    ProPlanCard(
                        price: price, saved: plan == .yearly ? prices.savedInAYear : nil,
                        isChosen: prices.price(chosen: chosen)?.plan == plan, isWide: isLarge
                    ) {
                        withAnimation(.snappy(duration: 0.2)) { chosen = plan }
                    }
                }
            }
        }
        // As high as the highest of them.
        .fixedSize(horizontal: false, vertical: true)
        .disabled(pro.isBusy)
        .sensoryFeedback(.selection, trigger: chosen)
    }

    private func buyButton(_ price: ProPrice) -> some View {
        Button {
            Task { await pro.buy(price.plan, in: ProStoreWindow(purchase: purchase)) }
        } label: {
            Group {
                if pro.isBusy {
                    ProgressView()
                } else {
                    Text(price.call)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .glassProminentButtonStyle()
        .controlSize(.large)
        .tint(.proButton)
        // Not while an approval is waited for: nobody says so when it is
        // refused, and then there would be no asking again.
        .disabled(pro.isBusy)
        .accessibilityIdentifier("BuyPro")
    }
}

extension ProPrices {
    /// What the chosen plan costs, or another where that one is not for sale.
    func price(chosen: ProPlan) -> ProPrice? {
        self[chosen] ?? plans.last.flatMap { self[$0] }
    }
}

// MARK: - In words

extension ProPrice {
    /// How often it is charged.
    var often: String {
        switch plan {
        case .monthly: String(localized: "a month", comment: "Under the price of a subscription")
        case .yearly: String(localized: "a year", comment: "Under the price of a subscription")
        case .lifetime: String(localized: "once", comment: "Under the price of what is bought once")
        }
    }

    /// What the button says that buys it. Not a word of free days: what is
    /// charged after them is what is agreed to.
    var call: String {
        guard freeDays == nil else { return String(localized: "Try OpenScreens Pro") }
        return switch plan {
        case .monthly: String(localized: "Get Pro for \(text) a Month")
        case .yearly: String(localized: "Get Pro for \(text) a Year")
        case .lifetime: String(localized: "Buy Once for \(text)")
        }
    }

    /// What is charged, and how often, in a sentence under that button.
    var terms: String {
        switch plan {
        case .monthly:
            String(localized: "\(text) every month until you cancel.")
        case .yearly:
            if let freeDays {
                String(localized: "\(text) a year after \(freeDays) free days, until you cancel.")
            } else {
                String(localized: "\(text) every year until you cancel.")
            }
        case .lifetime:
            String(localized: "No subscription. For all your iPhones and iPads.")
        }
    }
}

// MARK: - A plan

/// A plan and what it costs, to be chosen with a tap.
private struct ProPlanCard: View {
    let price: ProPrice
    /// How much less it is than paying by the month, in hundredths.
    let saved: Int?
    let isChosen: Bool
    let isWide: Bool
    let action: () -> Void

    /// What else there is to say of it, smaller, and beneath what it costs.
    private var notes: [String] {
        [
            price.freeDays.map { String(localized: "\($0) days free first") },
            price.aMonth.map { String(localized: "\($0) a month") },
            price.freeDays == nil ? saved.map { String(localized: "Save \($0)%") } : nil,
        ].compactMap(\.self)
    }

    var body: some View {
        Button(action: action) {
            Group {
                if isWide { row } else { column }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                isChosen ? AnyShapeStyle(Color.proButton.opacity(0.12)) : AnyShapeStyle(Color(.secondarySystemBackground)),
                in: shape)
            .overlay {
                shape.strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 2)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("ProPlan.\(price.plan.rawValue)")
    }

    private var shape: some InsettableShape { .rect(cornerRadius: 18, style: .continuous) }

    private var column: some View {
        VStack(spacing: 1) {
            Text(price.plan.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            Text(price.text)
                .font(.title2.weight(.bold))
                .monospacedDigit()
            Text(price.often)
                .font(.footnote.weight(.medium))
            if !notes.isEmpty {
                VStack(spacing: 0) {
                    ForEach(notes, id: \.self) { Text($0) }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.top, 3)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
    }

    private var row: some View {
        HStack(spacing: 12) {
            Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isChosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            VStack(alignment: .leading, spacing: 2) {
                Text(price.plan.name)
                    .font(.subheadline.weight(.semibold))
                Text("\(price.text) \(price.often)")
                    .font(.title3.weight(.bold))
                ForEach(notes, id: \.self) { note in
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(16)
    }

    private var spoken: String {
        ([price.plan.name, "\(price.text) \(price.often)"] + notes).joined(separator: ", ")
    }
}

// MARK: - What goes with it

/// A way to have an earlier purchase back, who hears of a purchase, and the
/// terms it is made under.
struct ProLinks: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { links }
            VStack(spacing: 10) { links }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .tint(.secondary)
    }

    @ViewBuilder
    private var links: some View {
        if model.pro.standing != .pro {
            Button("Restore Purchases") {
                Task { await model.pro.restore() }
            }
            .buttonStyle(.borderless)
            .disabled(model.pro.isBusy)
        }
        Link("Privacy Policy", destination: AppLinks.privacyPolicy)
        Link("Terms of Use", destination: AppLinks.termsOfUse)
    }
}
#endif
